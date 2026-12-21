let stopRequested = false;
let currentDownloadPrefix = "";

chrome.downloads.onDeterminingFilename.addListener((item, suggest) => {
  if (currentDownloadPrefix && item.filename.toLowerCase().endsWith(".pdf")) {
    suggest({ filename: `${currentDownloadPrefix}.pdf`, conflictAction: "uniquify" });
  }
});

const wait = (ms) => new Promise((r) => setTimeout(r, ms));

function waitForTabLoad(tabId) {
  return new Promise((resolve) => {
    chrome.tabs.get(tabId, (tab) => {
      if (chrome.runtime.lastError || !tab || tab.status === "complete") {
        resolve();
        return;
      }
      const timer = setTimeout(() => {
        chrome.tabs.onUpdated.removeListener(listener);
        resolve();
      }, 15000);
      const listener = (id, info) => {
        if (id === tabId && info.status === "complete") {
          clearTimeout(timer);
          chrome.tabs.onUpdated.removeListener(listener);
          resolve();
        }
      };
      chrome.tabs.onUpdated.addListener(listener);
    });
  });
}

async function processFormTab(tabId, delayMs, formType) {
  await wait(1500);

  // Run Step 2 (DSE for Form 6 only) -> Step 3 (AERO Action) -> Download Checklist (Before FVR) -> Popup Download Checklist
  await chrome.scripting.executeScript({
    target: { tabId },
    func: async (delay, fType) => {
      const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
      const findByText = (selectors, text, exact = false) => {
        const lower = text.toLowerCase();
        return Array.from(document.querySelectorAll(selectors)).find((el) => {
          const t = (el.innerText || el.textContent || "").trim().toLowerCase();
          return exact ? t === lower : t.includes(lower);
        });
      };
      const waitForElement = async (selectors, text, timeoutMs = 15000, exact = false) => {
        const start = Date.now();
        while (Date.now() - start < timeoutMs) {
          const el = findByText(selectors, text, exact);
          if (el) return el;
          await sleep(400);
        }
        return null;
      };

      const smartClick = (el) => {
        if (!el) return;
        el.scrollIntoView({ block: "center" });
        el.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
        if (el.parentElement) el.parentElement.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
      };

      if (fType === "6") {
        // Form 6: Step 1 -> Step 2 (DSE)
        const step2 = (await waitForElement("button, a", "next step", 15000)) ||
                      (await waitForElement("span, p, div, button, a, li", "dse", 3000, true));
        if (step2) { smartClick(step2); await sleep(delay); }
      }

      // Form 6 Step 3 / Form 7 Direct: AERO Action
      const step3 = (await waitForElement("button, a", "next step", 10000)) ||
                    (await waitForElement("span, p, div, button, a, li", "aero action", 3000, true));
      if (step3) { smartClick(step3); await sleep(delay); }

      // Scroll down and wait for [Download Checklist (Before FVR)]
      const beforeFvrBtn = await waitForElement("button, a, [role='button']", "download checklist (before fvr)", 12000);
      if (beforeFvrBtn) {
        beforeFvrBtn.scrollIntoView({ behavior: "smooth", block: "center" });
        beforeFvrBtn.click();
        await sleep(delay);
      }

      // Wait for popup modal's [Download Checklist] button
      const startModal = Date.now();
      let modalDlBtn = null;
      while (Date.now() - startModal < 10000) {
        modalDlBtn = Array.from(document.querySelectorAll("button, a, [role='button']"))
          .find((el) => {
            const t = (el.innerText || el.textContent || "").trim().toLowerCase();
            return t === "download checklist" || (t.includes("download checklist") && !t.includes("before fvr"));
          });
        if (modalDlBtn) break;
        await sleep(400);
      }
      if (modalDlBtn) {
        modalDlBtn.click();
        await sleep(2500);
      }
    },
    args: [delayMs, formType]
  });
}

chrome.runtime.onMessage.addListener((msg) => {
  if (msg.action === "STOP") {
    stopRequested = true;
    return;
  }

  if (msg.action === "START") {
    stopRequested = false;
    (async () => {
      const { tabId, delayMs, formType } = msg;

      // Collect all Action links/URLs or row indices from Tab 1
      const [{ result: rowCount }] = await chrome.scripting.executeScript({
        target: { tabId },
        func: () => document.querySelectorAll("table tbody tr").length
      });

      for (let i = 0; i < rowCount; i++) {
        if (stopRequested) break;

        // Ctrl+Click the Action icon in row i on Tab 1 so it opens in a new tab
        const beforeTabs = await chrome.tabs.query({ currentWindow: true });
        const beforeIds = new Set(beforeTabs.map((t) => t.id));

        const [{ result: rowMeta }] = await chrome.scripting.executeScript({
          target: { tabId },
          func: (idx) => {
            const rows = document.querySelectorAll("table tbody tr");
            const row = rows[idx];
            if (!row) return null;
            const cells = Array.from(row.querySelectorAll("td"));
            const headers = Array.from(document.querySelectorAll("table thead th")).map((th) => (th.innerText || "").trim().toLowerCase());
            const refIdx  = headers.findIndex((h) => h.includes("reference") || h.includes("ref"));
            const partIdx = headers.findIndex((h) => h.includes("part"));
            const refNo   = (cells[refIdx >= 0 ? refIdx : 1]?.innerText || "").trim().replace(/[^a-zA-Z0-9_-]/g, "");
            let partNo    = (partIdx >= 0 ? (cells[partIdx]?.innerText || "") : "").trim();
            if (!/^\d{1,3}$/.test(partNo)) {
              const numCell = cells.slice(1).find((c) => /^\d{1,3}$/.test((c.innerText || "").trim()));
              partNo = numCell ? numCell.innerText.trim() : "0";
            }
            const actionCell = row.querySelector("td:last-child");
            const target = (actionCell && actionCell.querySelector("a, button, i, svg")) || actionCell;
            if (target) {
              target.scrollIntoView({ block: "center" });
              target.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, ctrlKey: true, metaKey: true }));
            }
            return { refNo, partNo };
          },
          args: [i]
        });

        currentDownloadPrefix = (rowMeta && rowMeta.refNo)
          ? `Part_${rowMeta.partNo || "0"}_${rowMeta.refNo}`
          : "";

        await wait(1000);
        const afterTabs = await chrome.tabs.query({ currentWindow: true });
        const newTab = afterTabs.find((t) => !beforeIds.has(t.id));

        if (newTab) {
          await waitForTabLoad(newTab.id);
          await processFormTab(newTab.id, delayMs, formType || "6");
          await chrome.tabs.remove(newTab.id).catch(() => {});
          await wait(500);
        }
      }
    })();
  }
});
