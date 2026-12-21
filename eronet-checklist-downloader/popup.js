document.getElementById("start-btn").addEventListener("click", async () => {
  const delayMs = Math.max(800, Number(document.getElementById("delay-ms").value) || 1500);
  const formType = document.getElementById("form-type").value || "6";
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (!tab) return;

  chrome.runtime.sendMessage({ action: "START", tabId: tab.id, delayMs, formType });
  document.getElementById("status").textContent = "✅ प्रक्रिया सुरू झाली आहे! प्रत्येक फॉर्म नवीन टॅबमध्ये उघडून Checklist डाउनलोड होईल.";
});

document.getElementById("stop-btn").addEventListener("click", () => {
  chrome.runtime.sendMessage({ action: "STOP" });
  document.getElementById("status").textContent = "⏹ थांबवले.";
});
