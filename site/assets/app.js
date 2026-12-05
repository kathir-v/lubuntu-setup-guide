// Lubuntu Post-Install Guide — progressive enhancement only.
// The page is fully readable without JavaScript; this script adds:
//   1. Auto-numbered sections + table of contents (so reordering = moving a <section> block)
//   2. Copy buttons on every <pre> block
//   3. Real site URL in download commands (replaces __SITE__)
//   4. Highlighting of the current section in the sidebar
"use strict";

(function () {
  const siteBase = new URL(".", window.location.href).href.replace(/\/$/, "");

  // ---- 1. Number sections and build TOC ----------------------------------
  const tocList = document.querySelector("#toc-list");
  const sections = Array.from(document.querySelectorAll("section.step"));
  let n = 0;
  sections.forEach((section) => {
    const h2 = section.querySelector("h2");
    if (!h2 || !section.id) return;
    const isAppendix = section.classList.contains("appendix");
    if (!isAppendix) {
      n += 1;
      const num = document.createElement("span");
      num.className = "num";
      num.textContent = n + ".";
      h2.prepend(num);
    }
    if (tocList) {
      const li = document.createElement("li");
      if (isAppendix) li.className = "appendix";
      const a = document.createElement("a");
      a.href = "#" + section.id;
      // TOC label: data-toc attribute, or heading text without badges/number
      const headingText = Array.from(h2.childNodes)
        .filter((node) => node.nodeType === Node.TEXT_NODE)
        .map((node) => node.textContent)
        .join(" ")
        .trim();
      a.textContent = h2.dataset.toc || headingText || section.id;
      li.appendChild(a);
      tocList.appendChild(li);
    }
  });

  // ---- 2. Code blocks: wrap + copy button --------------------------------
  document.querySelectorAll("pre").forEach((pre) => {
    const code = pre.querySelector("code") || pre;
    code.textContent = code.textContent.replaceAll("__SITE__", siteBase);

    const wrap = document.createElement("div");
    wrap.className = "code";
    const head = document.createElement("div");
    head.className = "code-head";
    const label = document.createElement("span");
    label.textContent = pre.dataset.label || "terminal";
    const btn = document.createElement("button");
    btn.type = "button";
    btn.className = "copy-btn";
    btn.textContent = "Copy";
    btn.setAttribute("aria-label", "Copy code to clipboard");
    btn.addEventListener("click", () => copyText(code.textContent.trim(), btn));
    head.append(label, btn);
    pre.replaceWith(wrap);
    wrap.append(head, pre);
  });

  async function copyText(text, btn) {
    let ok = false;
    try {
      if (navigator.clipboard && window.isSecureContext) {
        await navigator.clipboard.writeText(text);
        ok = true;
      }
    } catch (_) { /* fall through to legacy path */ }
    if (!ok) {
      // Fallback for file:// previews / older browsers
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.setAttribute("readonly", "");
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      try { ok = document.execCommand("copy"); } catch (_) { ok = false; }
      ta.remove();
    }
    btn.textContent = ok ? "Copied ✓" : "Press Ctrl+C";
    btn.classList.toggle("copied", ok);
    setTimeout(() => { btn.textContent = "Copy"; btn.classList.remove("copied"); }, 1800);
  }

  // ---- 3. Highlight current section in TOC -------------------------------
  const links = new Map(
    Array.from(document.querySelectorAll(".toc a")).map((a) => [a.hash.slice(1), a])
  );
  if ("IntersectionObserver" in window && links.size) {
    const observer = new IntersectionObserver((entries) => {
      entries.forEach((e) => {
        if (e.isIntersecting) {
          links.forEach((a) => a.classList.remove("active"));
          links.get(e.target.id)?.classList.add("active");
        }
      });
    }, { rootMargin: "0px 0px -70% 0px" });
    sections.forEach((s) => observer.observe(s));
  }

  // ---- 4. Mobile TOC toggle ----------------------------------------------
  const toggle = document.querySelector(".toc-toggle");
  const toc = document.querySelector(".toc");
  if (toggle && toc) {
    toggle.addEventListener("click", () => {
      const open = toc.classList.toggle("open");
      toggle.setAttribute("aria-expanded", String(open));
    });
    toc.addEventListener("click", (e) => {
      if (e.target.tagName === "A") toc.classList.remove("open");
    });
  }
})();
