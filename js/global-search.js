/* ==========================================================================
   eMudra CSC - Home Page Global Service Search with Live Dropdown
   ========================================================================== */
(function () {
  const BILINGUAL_MAP = [
    ["आधार", "aadhar aadhaar uidai"],
    ["उत्पन्न", "income utpanna"],
    ["इन्कम", "income utpanna"],
    ["जात", "caste jat"],
    ["रहिवासी", "domicile residence rahivasi"],
    ["वारस", "varas heir legal"],
    ["रेशन", "ration card"],
    ["मतदार", "voter election matdar ero"],
    ["सुनावणी", "hearing sunavni"],
    ["चारित्र्य", "character police verification"],
    ["राजपत्र", "gazette name change"],
    ["जन्म", "birth certificate janma"],
    ["मृत्यू", "death certificate mrutyu"],
    ["महसूल", "revenue mahasul 7/12 satbara bhumi"],
    ["७/१२", "7/12 satbara land"],
    ["पीक", "crop pikpera pmfby"],
    ["पुस्तकालय", "library pustakalay book"],
    ["वृत्तपत्र", "newspaper vruttapatra news"],
    ["ई-मुद्रा", "emudra dsc signature"],
    ["पासपोर्ट", "passport photo"],
    ["शपथपत्र", "affidavit pratidnya"]
  ];

  function buildSearchText(title, href, attrTitle) {
    let extra = "";
    const lower = title.toLowerCase();
    BILINGUAL_MAP.forEach(([mr, en]) => {
      if (lower.includes(mr)) extra += " " + en;
    });
    return `${title} ${href} ${attrTitle || ""} ${extra}`.toLowerCase();
  }

  function collectServices() {
    const map = new Map();
    const selectors = [
      ".hero-actions-grid a",
      ".dalan-buttons-grid a",
      "nav a",
      ".nav-links a"
    ];

    document.querySelectorAll(selectors.join(",")).forEach((el) => {
      const text = (el.textContent || "").replace(/\s+/g, " ").trim();
      const href = el.getAttribute("href") || "";
      if (!text || text.length < 2 || href === "#") return;
      const key = text + "|" + href;
      if (!map.has(key)) {
        map.set(key, {
          title: text,
          href,
          target: el.getAttribute("target") || "",
          searchText: buildSearchText(text, href, el.getAttribute("title")),
          el
        });
      }
    });

    if (Array.isArray(window.servicesData)) {
      window.servicesData.forEach((s) => {
        const title = s.title || s.name || "";
        const href = s.url || s.link || s.href || "";
        if (title && href) {
          const key = title + "|" + href;
          if (!map.has(key)) map.set(key, { title, href, target: "_blank", searchText: buildSearchText(title, href, ""), el: null });
        }
      });
    }
    return Array.from(map.values());
  }

  function initGlobalSearch() {
    const input = document.getElementById("global-service-search");
    const dropdown = document.getElementById("global-search-dropdown");
    if (!input || !dropdown) return;

    const services = collectServices();

    // Move dropdown to body with fixed positioning so parent overflow:hidden never clips it
    document.body.appendChild(dropdown);
    dropdown.style.position = "fixed";
    dropdown.style.zIndex = "99999";

    const positionDropdown = () => {
      const rect = input.getBoundingClientRect();
      dropdown.style.left = rect.left + "px";
      dropdown.style.width = rect.width + "px";
      dropdown.style.top = (rect.bottom + 6) + "px";
      dropdown.style.right = "auto";
    };

    const render = (q) => {
      const query = q.trim().toLowerCase();
      if (!query) {
        dropdown.style.display = "none";
        dropdown.innerHTML = "";
        return;
      }
      positionDropdown();

      const matches = services.filter((s) => s.searchText.includes(query)).slice(0, 12);
      if (matches.length === 0) {
        dropdown.innerHTML = `<div style="padding:12px 16px;color:#94a3b8;font-size:0.88rem;">"${q}" साठी कोणतीही सेवा सापडली नाही.</div>`;
        dropdown.style.display = "block";
        return;
      }

      dropdown.innerHTML = matches.map((m, idx) => `
        <div class="gs-item" data-idx="${idx}" style="display:flex;align-items:center;justify-content:space-between;padding:10px 16px;cursor:pointer;border-bottom:1px solid rgba(148,163,184,0.12);color:#f8fafc;font-size:0.9rem;transition:background 0.15s;">
          <span><i class="fa-solid fa-magnifying-glass" style="color:#38bdf8;margin-right:8px;font-size:0.8rem;"></i>${m.title}</span>
          <span style="font-size:0.75rem;color:#38bdf8;font-weight:700;">उघडा <i class="fa-solid fa-arrow-right"></i></span>
        </div>
      `).join("");

      dropdown.style.display = "block";

      dropdown.querySelectorAll(".gs-item").forEach((row) => {
        row.addEventListener("mouseenter", () => { row.style.background = "rgba(56,189,248,0.15)"; });
        row.addEventListener("mouseleave", () => { row.style.background = "transparent"; });
        row.addEventListener("click", () => {
          const item = matches[Number(row.dataset.idx)];
          dropdown.style.display = "none";
          if (item.href && item.href !== "#") {
            window.open(item.href, "_blank", "noopener");
          } else if (item.el && typeof item.el.onclick === "function") {
            item.el.click();
          }
        });
      });
    };

    input.addEventListener("input", () => render(input.value));
    input.addEventListener("focus", () => { if (input.value.trim()) render(input.value); });

    document.addEventListener("click", (e) => {
      if (!input.contains(e.target) && !dropdown.contains(e.target)) {
        dropdown.style.display = "none";
      }
    });
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initGlobalSearch);
  } else {
    initGlobalSearch();
  }
})();
