/* ==========================================================================
   eMudra CSC - Home Page File Upload & Save Vault (Admin-Only Delete)
   ========================================================================== */
(function () {
  // Google Drive Apps Script Web App URL (>= 100 MB फाईल्ससाठी):
  const GDRIVE_WEBAPP_URL = "https://script.google.com/macros/s/AKfycbypknVF80lJG8alzyKh4LGHy9aVNiQ4AfKhTWa7zoCkmmiziSWC-wriOM6rIU0wPqap/exec";
  // GitHub Repo (< 100 MB फाईल्ससाठी):
  const GITHUB_REPO = "emudracsc/index";
  const GITHUB_BRANCH = "main";
  const GITHUB_LIMIT_BYTES = 100 * 1024 * 1024; // 100 MB
  const GH_TOKEN_KEY = "emudra_gh_token";

  const DB_NAME = "eMudraFileVault";
  const STORE_NAME = "files";
  const ADMIN_PASS = "admin@123"; // Change Admin Password here
  const SESSION_KEY = "emudra_vault_admin";

  let db = null;

  window.openVaultModal = function (mode) {
    const modal = document.getElementById("upload-vault-section");
    const uploadView = document.getElementById("vault-upload-view");
    const listView = document.getElementById("vault-list-view");
    if (!modal) return;
    if (uploadView) uploadView.style.display = (mode === "upload") ? "block" : "none";
    if (listView) listView.style.display = (mode === "list") ? "block" : "none";
    modal.style.display = "flex";
    if (mode === "list") renderFiles();
  };

  function isAdmin() {
    return sessionStorage.getItem(SESSION_KEY) === "1";
  }

  function openDB() {
    return new Promise((resolve, reject) => {
      const req = indexedDB.open(DB_NAME, 1);
      req.onupgradeneeded = (e) => {
        const database = e.target.result;
        if (!database.objectStoreNames.contains(STORE_NAME)) {
          database.createObjectStore(STORE_NAME, { keyPath: "id", autoIncrement: true });
        }
      };
      req.onsuccess = (e) => { db = e.target.result; resolve(db); };
      req.onerror = (e) => reject(e.target.error);
    });
  }

  function formatSize(bytes) {
    if (bytes < 1024) return bytes + " B";
    if (bytes < 1048576) return (bytes / 1024).toFixed(1) + " KB";
    return (bytes / 1048576).toFixed(2) + " MB";
  }

  function updateAdminUI() {
    const badge = document.getElementById("vault-admin-status");
    const loginBtn = document.getElementById("vault-admin-login-btn");
    const logoutBtn = document.getElementById("vault-admin-logout-btn");
    const modal = document.getElementById("upload-vault-section");
    const openModalBtn = document.getElementById("open-vault-modal-btn");
    const openListBtn = document.getElementById("open-vault-list-btn");
    const closeModalBtn = document.getElementById("close-vault-modal-btn");
    const uploadView = document.getElementById("vault-upload-view");
    const listView = document.getElementById("vault-list-view");

    if (openModalBtn && modal) {
      openModalBtn.addEventListener("click", () => {
        if (uploadView) uploadView.style.display = "block";
        if (listView) listView.style.display = "none";
        modal.style.display = "flex";
      });
    }
    if (openListBtn && modal) {
      openListBtn.addEventListener("click", () => {
        if (uploadView) uploadView.style.display = "none";
        if (listView) listView.style.display = "block";
        modal.style.display = "flex";
        renderFiles();
      });
    }
    if (closeModalBtn && modal) {
      closeModalBtn.addEventListener("click", () => { modal.style.display = "none"; });
    }
    if (modal) {
      modal.addEventListener("click", (e) => {
        if (e.target === modal) modal.style.display = "none";
      });
    }
    if (!badge) return;

    if (isAdmin()) {
      badge.textContent = "🔓 Admin Logged In (Delete Enabled)";
      badge.style.background = "rgba(16, 185, 129, 0.18)";
      badge.style.color = "#10b981";
      badge.style.borderColor = "#10b981";
      if (loginBtn) loginBtn.style.display = "none";
      if (logoutBtn) logoutBtn.style.display = "inline-flex";
    } else {
      badge.textContent = "🔒 Delete Locked (Admin Only)";
      badge.style.background = "rgba(239, 68, 68, 0.14)";
      badge.style.color = "#f87171";
      badge.style.borderColor = "#ef4444";
      if (loginBtn) loginBtn.style.display = "inline-flex";
      if (logoutBtn) logoutBtn.style.display = "none";
    }
  }

  async function renderFiles() {
    const listEl = document.getElementById("vault-file-list");
    if (!listEl || !db) return;

    const tx = db.transaction(STORE_NAME, "readonly");
    const store = tx.objectStore(STORE_NAME);
    const req = store.getAll();

    req.onsuccess = () => {
      const allItems = (req.result || []).sort((a, b) => b.id - a.id);
      const filterEl = document.getElementById("vault-folder-filter");
      let activeFolder = "ALL";

      if (filterEl) {
        activeFolder = filterEl.value || "ALL";
        const folders = Array.from(new Set(allItems.map((x) => x.folder || "सामान्य (General)")));
        filterEl.innerHTML = `<option value="ALL">सर्व फोल्डर्स (${allItems.length})</option>` +
          folders.map((f) => `<option value="${f}" ${f === activeFolder ? "selected" : ""}>📁 ${f}</option>`).join("");
        if (activeFolder !== "ALL" && !folders.includes(activeFolder)) activeFolder = "ALL";
      }

      const searchEl = document.getElementById("vault-search-input");
      const q = (searchEl && searchEl.value.trim().toLowerCase()) || "";

      const items = allItems.filter((x) => {
        const matchFolder = (activeFolder === "ALL") || ((x.folder || "सामान्य (General)") === activeFolder);
        if (!matchFolder) return false;
        if (!q) return true;
        return (x.title || "").toLowerCase().includes(q) ||
               (x.description || "").toLowerCase().includes(q) ||
               (x.name || "").toLowerCase().includes(q) ||
               (x.folder || "").toLowerCase().includes(q);
      });

      if (items.length === 0) {
        listEl.innerHTML = `<div style="text-align:center;padding:1.5rem;color:#94a3b8;">अजून कोणतीही फाइल अपलोड केलेली नाही. वरून फाइल निवडा आणि <b>Upload & Save</b> वर क्लिक करा.</div>`;
        return;
      }

      const admin = isAdmin();
      listEl.innerHTML = items.map((item) => {
        const delBtn = admin
          ? `<button class="vault-del-btn" data-id="${item.id}" style="background:#ef4444;color:#fff;border:none;padding:6px 14px;cursor:pointer;font-size:0.82rem;font-weight:700;"><i class="fa-solid fa-trash"></i> Delete</button>`
          : `<button class="vault-locked-btn" title="फक्त Admin लॉगिनने डिलीट करता येईल" style="background:#334155;color:#94a3b8;border:1px solid #475569;padding:6px 14px;cursor:not-allowed;font-size:0.82rem;"><i class="fa-solid fa-lock"></i> Admin Only</button>`;

        return `
          <div style="display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:0.75rem;padding:0.85rem 1rem;background:rgba(15,23,42,0.55);border:1px solid rgba(148,163,184,0.2);border-radius:14px;">
            <div style="min-width:200px;flex:1;">
              <div style="font-weight:700;color:#f8fafc;font-size:0.95rem;">
                <span style="display:inline-block;background:rgba(251,191,36,0.16);color:#fbbf24;border:1px solid rgba(251,191,36,0.35);padding:2px 8px;border-radius:9999px;font-size:0.72rem;margin-right:6px;">📁 ${item.folder || "सामान्य"}</span>
                <i class="fa-solid fa-file-lines" style="color:#38bdf8;margin-right:6px;"></i>${item.title || item.name}
              </div>
              ${item.description ? `<div style="font-size:0.82rem;color:#cbd5e1;margin-top:3px;">${item.description}</div>` : ""}
              <div style="font-size:0.78rem;color:#94a3b8;margin-top:2px;">${item.name} • ${formatSize(item.size)} • ${item.date}</div>
            </div>
            <div style="display:flex;align-items:center;gap:0.5rem;">
              <button class="vault-dl-btn" data-id="${item.id}" style="background:linear-gradient(135deg,#0284c7,#2563eb);color:#fff;border:none;padding:6px 14px;cursor:pointer;font-size:0.82rem;font-weight:700;"><i class="fa-solid fa-download"></i> View / Save</button>
              ${delBtn}
            </div>
          </div>`;
      }).join("");

      listEl.querySelectorAll(".vault-dl-btn").forEach((btn) => {
        btn.addEventListener("click", () => downloadFile(Number(btn.dataset.id)));
      });
      listEl.querySelectorAll(".vault-del-btn").forEach((btn) => {
        btn.addEventListener("click", () => deleteFile(Number(btn.dataset.id)));
      });
      listEl.querySelectorAll(".vault-locked-btn").forEach((btn) => {
        btn.addEventListener("click", () => promptAdminLogin());
      });
    };
  }

  function downloadFile(id) {
    const tx = db.transaction(STORE_NAME, "readonly");
    const req = tx.objectStore(STORE_NAME).get(id);
    req.onsuccess = () => {
      const item = req.result;
      if (!item) return;
      const url = URL.createObjectURL(item.blob);
      const a = document.createElement("a");
      a.href = url;
      a.download = item.name;
      document.body.appendChild(a);
      a.click();
      a.remove();
      setTimeout(() => URL.revokeObjectURL(url), 2000);
    };
  }

  function deleteFile(id) {
    if (!isAdmin()) {
      alert("फक्त Admin लॉगिननेच फाइल डिलीट करता येते!");
      return;
    }
    if (!confirm("ही फाइल कायमची डिलीट करायची का?")) return;
    const tx = db.transaction(STORE_NAME, "readwrite");
    tx.objectStore(STORE_NAME).delete(id);
    tx.oncomplete = () => renderFiles();
  }

  function promptAdminLogin() {
    const pass = prompt("Admin Password टाका (फाइल Delete करण्यासाठी):");
    if (pass === null) return;
    if (pass === ADMIN_PASS) {
      sessionStorage.setItem(SESSION_KEY, "1");
      updateAdminUI();
      renderFiles();
    } else {
      alert("चुकीचा Admin Password!");
    }
  }

  async function initVault() {
    try {
      await openDB();
    } catch (e) {
      console.warn("Vault IndexedDB fallback unavailable:", e);
    }

    const uploadBtn = document.getElementById("vault-upload-btn");
    const fileInput = document.getElementById("vault-file-input");
    const folderInput = document.getElementById("vault-folder-input");
    const titleInput = document.getElementById("vault-title-input");
    const descInput = document.getElementById("vault-desc-input");
    const filterEl = document.getElementById("vault-folder-filter");
    const searchEl = document.getElementById("vault-search-input");
    const loginBtn = document.getElementById("vault-admin-login-btn");
    const logoutBtn = document.getElementById("vault-admin-logout-btn");
    const modal = document.getElementById("upload-vault-section");
    const openModalBtn = document.getElementById("open-vault-modal-btn");
    const openListBtn = document.getElementById("open-vault-list-btn");
    const closeModalBtn = document.getElementById("close-vault-modal-btn");
    const uploadView = document.getElementById("vault-upload-view");
    const listView = document.getElementById("vault-list-view");

    if (openModalBtn && modal) {
      openModalBtn.addEventListener("click", () => {
        if (uploadView) uploadView.style.display = "block";
        if (listView) listView.style.display = "none";
        modal.style.display = "flex";
      });
    }
    if (openListBtn && modal) {
      openListBtn.addEventListener("click", () => {
        if (uploadView) uploadView.style.display = "none";
        if (listView) listView.style.display = "block";
        modal.style.display = "flex";
        renderFiles();
      });
    }
    if (closeModalBtn && modal) {
      closeModalBtn.addEventListener("click", () => { modal.style.display = "none"; });
    }
    if (modal) {
      modal.addEventListener("click", (e) => {
        if (e.target === modal) modal.style.display = "none";
      });
    }

    if (filterEl) filterEl.addEventListener("change", renderFiles);
    if (searchEl) searchEl.addEventListener("input", renderFiles);

    if (uploadBtn && fileInput) {
      uploadBtn.addEventListener("click", async () => {
        const files = fileInput.files;
        if (!files || files.length === 0) {
          alert("कृपया आधी एक किंवा अधिक फाईल्स निवडा!");
          return;
        }
        const folderName = (folderInput && folderInput.value.trim()) || "सामान्य (General)";
        const baseTitle = (titleInput && titleInput.value.trim()) || "";
        const desc = (descInput && descInput.value.trim()) || "";
        const statusEl = document.getElementById("vault-upload-status");
        const showStatus = (msg, ok) => {
          if (!statusEl) return;
          statusEl.style.display = "block";
          statusEl.textContent = msg;
          statusEl.style.background = ok ? "rgba(16, 185, 129, 0.18)" : "rgba(239, 68, 68, 0.18)";
          statusEl.style.color = ok ? "#34d399" : "#f87171";
          statusEl.style.border = ok ? "1px solid #10b981" : "1px solid #ef4444";
          clearTimeout(statusEl._t);
          statusEl._t = setTimeout(() => { statusEl.style.display = "none"; }, 4500);
        };

        if (GDRIVE_WEBAPP_URL) {
          try {
            let ghCount = 0, gdCount = 0;
            for (let i = 0; i < files.length; i++) {
              const f = files[i];
              const base64 = await new Promise((resolve, reject) => {
                const reader = new FileReader();
                reader.onload = () => resolve(reader.result.split(",")[1]);
                reader.onerror = reject;
                reader.readAsDataURL(f);
              });

              if (f.size < GITHUB_LIMIT_BYTES) {
                // < 100 MB -> Save on GitHub via Vercel /api/upload (uses Vercel GITHUB_TOKEN)
                showStatus(`⏳ "${f.name}" (< 100 MB) GitHub वर अपलोड होत आहे...`, true);
                const ghRes = await fetch("/api/upload", {
                  method: "POST",
                  headers: { "Content-Type": "application/json" },
                  body: JSON.stringify({
                    folder: folderName,
                    name: f.name,
                    content: base64
                  })
                });
                const errData = await ghRes.json().catch(() => ({}));
                if (!ghRes.ok || !errData.ok) {
                  throw new Error(errData.error || "GitHub upload failed");
                }
                ghCount++;
              } else {
                // >= 100 MB -> Save on Google Drive
                showStatus(`⏳ "${f.name}" (>= 100 MB) Google Drive वर अपलोड होत आहे...`, true);
                const payload = {
                  folder: folderName,
                  title: baseTitle ? (files.length > 1 ? `${baseTitle} (${i + 1})` : baseTitle) : f.name,
                  description: desc,
                  name: f.name,
                  mimeType: f.type || "application/octet-stream",
                  base64
                };
                const res = await fetch(GDRIVE_WEBAPP_URL, {
                  method: "POST",
                  headers: { "Content-Type": "text/plain;charset=utf-8" },
                  body: JSON.stringify(payload)
                });
                const data = await res.json();
                if (!data.ok) throw new Error(data.error || "Drive upload failed");
                gdCount++;
              }
            }
            fileInput.value = "";
            if (titleInput) titleInput.value = "";
            if (descInput) descInput.value = "";
            showStatus(`✅ अपलोड पूर्ण! (GitHub: ${ghCount} फाईल, Google Drive: ${gdCount} फाईल)`, true);
          } catch (err) {
            showStatus("❌ अपलोडमध्ये त्रुटी आली: " + err.message, false);
          }
          return;
        }

        const tx = db.transaction(STORE_NAME, "readwrite");
        const store = tx.objectStore(STORE_NAME);
        for (let i = 0; i < files.length; i++) {
          const f = files[i];
          store.add({
            folder: folderName,
            title: baseTitle ? (files.length > 1 ? `${baseTitle} (${i + 1})` : baseTitle) : f.name,
            description: desc,
            name: f.name,
            size: f.size,
            type: f.type,
            date: new Date().toLocaleString("mr-IN"),
            blob: f
          });
        }
        tx.oncomplete = () => {
          fileInput.value = "";
          if (titleInput) titleInput.value = "";
          if (descInput) descInput.value = "";
          showStatus(`✅ ${files.length} फाईल "${folderName}" फोल्डरमध्ये यशस्वीरित्या सेव्ह झाली!`, true);
          renderFiles();
        };
        tx.onerror = () => {
          showStatus("❌ फाईल अपलोड / सेव्ह करताना त्रुटी आली! कृपया पुन्हा प्रयत्न करा.", false);
        };
      });
    }

    if (loginBtn) loginBtn.addEventListener("click", promptAdminLogin);
    if (logoutBtn) {
      logoutBtn.addEventListener("click", () => {
        sessionStorage.removeItem(SESSION_KEY);
        updateAdminUI();
        renderFiles();
      });
    }

    updateAdminUI();
    renderFiles();
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", initVault);
  } else {
    initVault();
  }
})();
