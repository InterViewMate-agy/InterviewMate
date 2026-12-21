import Foundation

/// Incremental Server-Sent Events (SSE) parser supporting arbitrary byte chunking,
/// multi-byte UTF-8 safety across chunk boundaries, `\n` / `\r\n` / `\r` line endings,
/// multi-line `data:` blocks, `: comment` keepalives, blank event delimiters,
/// bulk slice scanning, CoW-safe buffer reuse, and hard OOM line/event size caps.
public struct SSELineParser: Sendable {
    public static let defaultMaxLineBytes = 1_048_576   // 1 MB
    public static let defaultMaxEventBytes = 4_194_304  // 4 MB
    private static let retainedLineCapacityLimit = 65_536

    public let maxLineBytes: Int
    public let maxEventBytes: Int

    private var lineBuffer = Data()
    private var dataLines: [String] = []
    private var currentEventBytes = 0
    private var skipNextLF = false
    private var hasProcessedFirstLine = false
    private var droppingOversizedLine = false
    private var droppingOversizedEvent = false

    public init(
        maxLineBytes: Int = SSELineParser.defaultMaxLineBytes,
        maxEventBytes: Int = SSELineParser.defaultMaxEventBytes
    ) {
        self.maxLineBytes = max(1, maxLineBytes)
        self.maxEventBytes = max(1, maxEventBytes)
    }

    /// Appends a single byte and returns a completed SSE event payload if a blank-line delimiter closed an event.
    @discardableResult
    public mutating func append(byte: UInt8) -> String? {
        if byte == 0x0D { // '\r'
            skipNextLF = true
            return flushCurrentLine()
        }
        if byte == 0x0A { // '\n'
            if skipNextLF {
                skipNextLF = false
                return nil
            }
            return flushCurrentLine()
        }
        skipNextLF = false
        if !droppingOversizedLine {
            if lineBuffer.count < maxLineBytes {
                lineBuffer.append(byte)
            } else {
                lineBuffer.removeAll(keepingCapacity: false)
                droppingOversizedLine = true
            }
        }
        return nil
    }

    /// Appends a chunk of raw UTF-8 bytes using bulk delimiter scanning and returns all completed SSE event payloads.
    public mutating func append(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        return data.withUnsafeBytes { rawBuffer in
            let byteBuffer = rawBuffer.bindMemory(to: UInt8.self)
            return appendBuffer(byteBuffer)
        }
    }

    /// Appends a UTF-8 string chunk scanning `utf8` bytes directly without redundant `Data` allocation.
    public mutating func append(_ string: String) -> [String] {
        guard !string.isEmpty else { return [] }
        if let result = string.utf8.withContiguousStorageIfAvailable({ buffer in
            appendBuffer(buffer)
        }) {
            return result
        }
        var events: [String] = []
        for byte in string.utf8 {
            if let event = append(byte: byte) {
                events.append(event)
            }
        }
        return events
    }

    /// Flushes any trailing line or buffered `data:` block at end-of-stream.
    public mutating func finish() -> [String] {
        var events: [String] = []
        if !lineBuffer.isEmpty || droppingOversizedLine {
            if let event = flushCurrentLine() {
                events.append(event)
            }
        }
        if let finalEvent = flushEvent() {
            events.append(finalEvent)
        }
        skipNextLF = false
        return events
    }

    // MARK: - Private Bulk Scanner & Line Processor

    private mutating func appendBuffer(_ buffer: UnsafeBufferPointer<UInt8>) -> [String] {
        guard let base = buffer.baseAddress, !buffer.isEmpty else { return [] }
        var events: [String] = []
        var cursor = 0
        let count = buffer.count

        while cursor < count {
            // Find next '\n' (0x0A) or '\r' (0x0D).
            var scan = cursor
            while scan < count {
                let b = base[scan]
                if b == 0x0A || b == 0x0D {
                    break
                }
                scan += 1
            }

            if scan > cursor {
                skipNextLF = false
                let runLength = scan - cursor
                if !droppingOversizedLine {
                    if lineBuffer.count + runLength <= maxLineBytes {
                        lineBuffer.append(base + cursor, count: runLength)
                    } else {
                        lineBuffer.removeAll(keepingCapacity: false)
                        droppingOversizedLine = true
                    }
                }
            }

            if scan < count {
                let delim = base[scan]
                if delim == 0x0D {
                    skipNextLF = true
                    if let event = flushCurrentLine() {
                        events.append(event)
                    }
                } else { // 0x0A
                    if skipNextLF {
                        skipNextLF = false
                    } else if let event = flushCurrentLine() {
                        events.append(event)
                    }
                }
                cursor = scan + 1
            } else {
                cursor = count
            }
        }

        return events
    }

    private mutating func flushCurrentLine() -> String? {
        if droppingOversizedLine {
            droppingOversizedLine = false
            lineBuffer.removeAll(keepingCapacity: false)
            return nil
        }

        var sliceStart = lineBuffer.startIndex
        if !hasProcessedFirstLine {
            hasProcessedFirstLine = true
            // Strip optional UTF-8 BOM (EF BB BF) at the very beginning of the stream without CoW copy.
            if lineBuffer.count >= 3 {
                let i0 = lineBuffer.startIndex
                let i1 = lineBuffer.index(after: i0)
                let i2 = lineBuffer.index(after: i1)
                if lineBuffer[i0] == 0xEF && lineBuffer[i1] == 0xBB && lineBuffer[i2] == 0xBF {
                    sliceStart = lineBuffer.index(after: i2)
                }
            }
        }

        // Decode directly from the slice BEFORE clearing `lineBuffer` to avoid CoW refcount bumps.
        let line = String(decoding: lineBuffer[sliceStart...], as: UTF8.self)
        let keepCap = lineBuffer.count <= Self.retainedLineCapacityLimit
        lineBuffer.removeAll(keepingCapacity: keepCap)
        return processLine(line)
    }

    private mutating func processLine(_ line: String) -> String? {
        if line.isEmpty {
            return flushEvent()
        }

        // Ignore SSE comments / keepalives (lines starting with ':').
        if line.hasPrefix(":") {
            return nil
        }

        let field: Substring
        let value: Substring
        if let colonIndex = line.firstIndex(of: ":") {
            field = line[..<colonIndex]
            let afterColon = line.index(after: colonIndex)
            if afterColon < line.endIndex, line[afterColon] == " " {
                value = line[line.index(after: afterColon)...]
            } else {
                value = line[afterColon...]
            }
        } else {
            field = line[...]
            value = ""
        }

        if field == "data", !droppingOversizedEvent {
            let addedBytes = value.utf8.count + (dataLines.isEmpty ? 0 : 1)
            if currentEventBytes + addedBytes <= maxEventBytes {
                dataLines.append(String(value))
                currentEventBytes += addedBytes
            } else {
                dataLines.removeAll(keepingCapacity: false)
                currentEventBytes = 0
                droppingOversizedEvent = true
            }
        }
        return nil
    }

    private mutating func flushEvent() -> String? {
        if droppingOversizedEvent {
            droppingOversizedEvent = false
            dataLines.removeAll(keepingCapacity: false)
            currentEventBytes = 0
            return nil
        }
        guard !dataLines.isEmpty else { return nil }
        let payload = dataLines.joined(separator: "\n")
        dataLines.removeAll(keepingCapacity: true)
        currentEventBytes = 0
        return payload
    }
}
