(() => {
  // Shared WAI-ARIA roving tabindex & Arrow/Home/End keyboard navigation for tablists
  function bindTablistNavigation(buttons, getCurrentIndex, selectIndex) {
    if (!buttons.length) return;
    const tablist = buttons[0].closest('[role="tablist"]');
    if (!tablist) return;

    tablist.addEventListener("keydown", (event) => {
      if (event.altKey || event.ctrlKey || event.metaKey) return;

      const current = getCurrentIndex();
      let next = null;

      if (event.key === "ArrowRight") {
        next = (current + 1) % buttons.length;
      } else if (event.key === "ArrowLeft") {
        next = (current - 1 + buttons.length) % buttons.length;
      } else if (event.key === "Home") {
        next = 0;
      } else if (event.key === "End") {
        next = buttons.length - 1;
      }

      if (next !== null) {
        event.preventDefault();
        selectIndex(next, { focus: true });
      }
    });
  }

  // 1. Framed Showcase Gallery (v0.0.3 screenshots with exact 2x dimensions)
  const slides = [
    {
      id: "whisper-ribbon",
      src: "assets/v3-ambient-whisper.png",
      width: 1120,
      height: 208,
      alt: "InterviewMate 560×104 Matte Obsidian Whisper Ribbon displaying a 1-line Lead cue, supporting bullet, TTL hairline, and Expand control",
      caption:
        "Ambient Whisper Ribbon — slips out under the camera for instant Lead hooks and proactive micro-cues, then auto-recedes cleanly.",
      bezelClass: "is-whisper",
    },
    {
      id: "ambient-capsule",
      src: "assets/v3-ambient-dormant.png",
      width: 472,
      height: 72,
      alt: "InterviewMate 236×36 Top-Center Ambient Dormant Capsule with stealth dot, live 5-bar waveform, and active LeetCode Gemini 4 Neon badge",
      caption:
        "Dormant Ambient Capsule — rests silently below your webcam with a live 5-bar waveform, ghost dimming, and zero-Accessibility hover-to-wake.",
      bezelClass: "is-dormant",
    },
    {
      id: "frosted-glass",
      src: "assets/v3-ambient-whisper-frosted.png",
      width: 1120,
      height: 208,
      alt: "InterviewMate Frosted Glass Whisper Ribbon rendered with native macOS NSVisualEffectView translucency inside the single stealth panel",
      caption:
        "Frosted Glass Surface — optional macOS NSVisualEffectView backdrop inside the single StealthPanel, verified cgSharingState = 0.",
      bezelClass: "is-whisper",
    },
    {
      id: "expanded-hud",
      src: "assets/v3-interview-leetcode.png",
      width: 1560,
      height: 1120,
      alt: "InterviewMate Expanded Locked Stealth HUD in LeetCode preset with streaming answer, Swift code block, and quick refinement chips",
      caption:
        "Expanded Stealth HUD — auto-escalates when code blocks or diffs stream, dims gently when idle, and guards exit with a 1.5s hold.",
      bezelClass: "",
    },
    {
      id: "maintenance-studio",
      src: "assets/v3-maintenance-launch.png",
      width: 2040,
      height: 1360,
      alt: "InterviewMate Maintenance Studio showing the 6 specialized interview presets, Ambient Presence configuration, Gemini 4+ chain, and launch CTA",
      caption:
        "Maintenance Studio — configure Ambient Presence, Frosted Glass, Gemini 4+ fallback chains, presets, and multi-display routing before the call.",
      bezelClass: "is-studio",
    },
  ];

  const slideButtons = Array.from(document.querySelectorAll("[data-slide-index]"));
  const stagePanel = document.getElementById("stage-panel");
  const stageBezel = document.getElementById("stage-bezel");
  const stageImg = document.getElementById("stage-img");
  const stageCaption = document.getElementById("stage-caption");
  let activeSlide = 0;
  let slideLoadToken = 0;

  function applySlidePresentation(item) {
    if (stageBezel) {
      stageBezel.classList.toggle("is-dormant", item.bezelClass === "is-dormant");
      stageBezel.classList.toggle("is-whisper", item.bezelClass === "is-whisper");
      stageBezel.classList.toggle("is-studio", item.bezelClass === "is-studio");
    }
    if (stageImg) {
      stageImg.width = item.width;
      stageImg.height = item.height;
      stageImg.alt = item.alt;
      if (stageImg.getAttribute("src") !== item.src) {
        stageImg.setAttribute("src", item.src);
      }
      stageImg.classList.remove("is-fading");
    }
    if (stageCaption) {
      stageCaption.textContent = item.caption;
    }
  }

  function setSlide(index, options = {}) {
    activeSlide = ((index % slides.length) + slides.length) % slides.length;
    const item = slides[activeSlide];

    slideButtons.forEach((btn, i) => {
      const selected = i === activeSlide;
      btn.classList.toggle("is-active", selected);
      btn.setAttribute("aria-selected", selected ? "true" : "false");
      btn.setAttribute("tabindex", selected ? "0" : "-1");
      if (selected && stagePanel && btn.id) {
        stagePanel.setAttribute("aria-labelledby", btn.id);
      }
    });

    if (options.focus && slideButtons[activeSlide]) {
      slideButtons[activeSlide].focus();
    }

    const token = ++slideLoadToken;
    if (!stageImg || stageImg.getAttribute("src") === item.src) {
      applySlidePresentation(item);
      return;
    }

    stageImg.classList.add("is-fading");
    const preloader = new Image();
    const finish = () => {
      if (token !== slideLoadToken) return;
      applySlidePresentation(item);
    };
    preloader.onload = finish;
    preloader.onerror = finish;
    preloader.src = item.src;

    if (preloader.complete && preloader.naturalWidth > 0) {
      preloader.onload = null;
      preloader.onerror = null;
      requestAnimationFrame(finish);
    }
  }

  slideButtons.forEach((btn) => {
    btn.addEventListener("click", () => {
      const idx = Number(btn.dataset.slideIndex);
      if (!Number.isNaN(idx)) setSlide(idx);
    });
  });

  bindTablistNavigation(
    slideButtons,
    () => activeSlide,
    (idx, opts) => setSlide(idx, opts)
  );

  // 2. Interactive 6-Preset Detail Switcher
  const presets = [
    {
      name: "LeetCode & DSA",
      modeNote: "Coding · Medium Thinking",
      focus:
        "Optimal DSA patterns, from-scratch ML primitives (NumPy/PyTorch tensor shapes & stability), progressive systems coding, and crisp Big-O proofs.",
      memory: "Live Local Only — Global Memory & Prep Brief automatically excluded to prevent CV noise.",
      chain: "gemini-4-neon → gemini-4-hydrogen → gemini-4-carbon",
      chips: ["Debug Screen", "Optimize Big-O", "Edge Cases", "Dry-Run Trace", "Follow-Up Scale"],
    },
    {
      name: "System Design",
      modeNote: "Architecture · High Thinking",
      focus:
        "Distributed & ML/LLM architecture: QPS/VRAM/KV-cache math, 3D parallelism, RecSys funnels, on-device + Private Cloud Compute, and failover.",
      memory: "Global Architecture Docs + Prep Cheatsheets + Live Interviewer Constraints.",
      chain: "gemini-4-carbon → gemini-4-neon → gemini-4-hydrogen",
      chips: ["Scale & Math", "Bottlenecks", "Failure Modes", "Data Model & API", "30s Summary"],
    },
    {
      name: "Behavioral & Leadership",
      modeNote: "STAR Story · Low Thinking",
      focus:
        "Natural spoken STAR delivery prioritizing 60%+ personal 'I' decisions, verified metrics, and automatic story-uniqueness tracking.",
      memory: "Global STAR Stories + Projects + Live Story Deduplication (never repeats a story).",
      chain: "gemini-4-hydrogen → gemini-4-neon",
      chips: ["30s Spoken", "Sharper Impact", "My 'I' Decisions", "Likely Probe", "Shorter"],
    },
    {
      name: "Research & Project Deep Dive",
      modeNote: "Technical Defense · High Thinking",
      focus:
        "Defense of papers, decks & ablations, confounder isolation, 100x-scale architecture critiques, and iso-FLOP experimental design.",
      memory: "Research Decks + Project Briefs + Architecture Docs + Live Commitments.",
      chain: "gemini-4-carbon → gemini-4-neon → gemini-4-hydrogen",
      chips: ["Cite Metrics", "Why Not Alt?", "Ablation / Eval", "Limitations & Next", "30s Pitch"],
    },
    {
      name: "Quant & Trading",
      modeNote: "Quantitative · High Thinking",
      focus:
        "Probability, expected value, martingales, market making & adverse selection, game theory, statistics/time-series, and low-latency quant coding with boundary sanity checks.",
      memory: "Prep Brief + Live Local Only — Global CV/biography excluded to keep derivations distraction-free.",
      chain: "gemini-4-carbon → gemini-4-neon → gemini-4-hydrogen",
      chips: ["Check Math", "Fast Intuition", "Market Making", "Edge & Risk", "Code / Sim"],
    },
    {
      name: "General Technical",
      modeNote: "Balanced · Low Thinking",
      focus:
        "Direct lead thesis, concrete engineering trade-offs, and first-principles math / ML theory derivations with breaking-point checks.",
      memory: "Matched Global Profile + Active Prep Brief + Live Local Memory.",
      chain: "gemini-4-hydrogen → gemini-4-neon",
      chips: ["Debug Screen", "Go Deeper", "Edge Cases", "Shorter", "30s Spoken"],
    },
  ];

  const presetButtons = Array.from(document.querySelectorAll("[data-preset-index]"));
  const presetPanel = document.getElementById("preset-panel");
  const presetName = document.getElementById("preset-name");
  const presetModeNote = document.getElementById("preset-mode-note");
  const presetFocus = document.getElementById("preset-focus");
  const presetMemory = document.getElementById("preset-memory");
  const presetChain = document.getElementById("preset-chain");
  const presetChips = document.getElementById("preset-chips");
  let activePreset = 0;

  function setPreset(index, options = {}) {
    activePreset = ((index % presets.length) + presets.length) % presets.length;
    const p = presets[activePreset];

    presetButtons.forEach((btn, i) => {
      const selected = i === activePreset;
      btn.classList.toggle("is-active", selected);
      btn.setAttribute("aria-selected", selected ? "true" : "false");
      btn.setAttribute("tabindex", selected ? "0" : "-1");
      if (selected && presetPanel && btn.id) {
        presetPanel.setAttribute("aria-labelledby", btn.id);
      }
    });

    if (options.focus && presetButtons[activePreset]) {
      presetButtons[activePreset].focus();
    }

    if (presetName) presetName.textContent = p.name;
    if (presetModeNote) presetModeNote.textContent = p.modeNote;
    if (presetFocus) presetFocus.textContent = p.focus;
    if (presetMemory) presetMemory.textContent = p.memory;
    if (presetChain) presetChain.textContent = p.chain;
    if (presetChips) {
      presetChips.innerHTML = "";
      p.chips.forEach((label) => {
        const span = document.createElement("span");
        span.className = "quiet-chip";
        span.textContent = label;
        presetChips.appendChild(span);
      });
    }
  }

  presetButtons.forEach((btn) => {
    btn.addEventListener("click", () => {
      const idx = Number(btn.dataset.presetIndex);
      if (!Number.isNaN(idx)) setPreset(idx);
    });
  });

  bindTablistNavigation(
    presetButtons,
    () => activePreset,
    (idx, opts) => setPreset(idx, opts)
  );

  // 3. Copy quarantine command button with resilient fallback & single timer handle
  const copyBtn = document.getElementById("copy-quarantine-btn");
  const copyCmd = document.getElementById("quarantine-cmd");
  let copyResetTimer = null;

  function fallbackCopyWithTextarea(text) {
    const textarea = document.createElement("textarea");
    textarea.value = text;
    textarea.setAttribute("readonly", "");
    textarea.style.position = "fixed";
    textarea.style.top = "-9999px";
    textarea.style.left = "-9999px";
    textarea.style.opacity = "0";
    textarea.style.pointerEvents = "none";
    document.body.appendChild(textarea);

    let succeeded = false;
    try {
      textarea.focus({ preventScroll: true });
      textarea.select();
      textarea.setSelectionRange(0, text.length);
      succeeded = document.execCommand("copy");
    } catch {
      succeeded = false;
    } finally {
      document.body.removeChild(textarea);
    }
    return succeeded;
  }

  function selectCodeElement(el) {
    if (!window.getSelection || !document.createRange) return;
    const range = document.createRange();
    range.selectNodeContents(el);
    const selection = window.getSelection();
    if (!selection) return;
    selection.removeAllRanges();
    selection.addRange(range);
  }

  function scheduleCopyButtonReset(delayMs) {
    if (copyResetTimer !== null) {
      clearTimeout(copyResetTimer);
    }
    copyResetTimer = setTimeout(() => {
      copyBtn.textContent = "Copy";
      copyResetTimer = null;
    }, delayMs);
  }

  if (copyBtn && copyCmd) {
    copyBtn.addEventListener("click", async () => {
      const text = (copyCmd.textContent || "").trim();
      let copied = false;

      if (window.isSecureContext && navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        try {
          await navigator.clipboard.writeText(text);
          copied = true;
        } catch {
          copied = false;
        }
      }

      if (!copied) {
        copied = fallbackCopyWithTextarea(text);
      }

      if (copied) {
        copyBtn.textContent = "Copied";
        scheduleCopyButtonReset(1400);
      } else {
        selectCodeElement(copyCmd);
        copyBtn.textContent = "Selected";
        scheduleCopyButtonReset(2000);
      }
    });
  }

  // 4. Expandable 19 shortcuts disclosure
  const shortcutList = document.getElementById("shortcut-list");
  const disclosureBtn = document.getElementById("shortcuts-toggle");
  if (shortcutList && disclosureBtn) {
    disclosureBtn.addEventListener("click", () => {
      const expanded = shortcutList.classList.toggle("is-expanded");
      disclosureBtn.setAttribute("aria-expanded", expanded ? "true" : "false");
      disclosureBtn.textContent = expanded ? "Show essential shortcuts" : "Show all 19 shortcuts";
    });
  }

  setSlide(0);
  setPreset(0);
})();
