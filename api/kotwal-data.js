// Vercel Serverless Function: /api/kotwal-data
// Saves & loads Kotwal Hall Ticket Excel JSON directly on GitHub (emudracsc/index)

const REPO = "emudracsc/index";
const BRANCH = "main";
const FILE_PATH = "kotwal/hallticket_data.json";

async function ghFetch(options = {}, token) {
  return fetch(`https://api.github.com/repos/${REPO}/contents/${FILE_PATH}`, {
    ...options,
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
      "User-Agent": "Kotwal-HallTicket-Vercel",
      ...(options.headers || {}),
    },
  });
}

export default async function handler(req, res) {
  const token = process.env.GITHUB_TOKEN;
  if (!token) {
    return res.status(500).json({ ok: false, error: "GITHUB_TOKEN is not configured in Vercel." });
  }

  try {
    if (req.method === "GET") {
      const r = await ghFetch({ method: "GET" }, token);
      if (r.status === 404) return res.status(200).json({ ok: true, rawRows: [], rawLetterRows: [], fileName: "" });
      if (!r.ok) throw new Error("Failed to read from server");
      const data = await r.json();
      const parsed = JSON.parse(Buffer.from(data.content, "base64").toString("utf-8"));
      return res.status(200).json({ ok: true, ...parsed });
    }

    if (req.method === "POST") {
      const { rawRows, rawLetterRows, fileName } = req.body || {};
      if (!Array.isArray(rawRows)) {
        return res.status(400).json({ ok: false, error: "Invalid data" });
      }

      let sha = null;
      let history = [];
      const check = await ghFetch({ method: "GET" }, token);
      if (check.ok) {
        const existing = await check.json();
        sha = existing.sha;
        try {
          const prev = JSON.parse(Buffer.from(existing.content, "base64").toString("utf-8"));
          if (Array.isArray(prev.history)) history = prev.history;
        } catch (e) {}
      }

      const uploadedAt = new Date().toLocaleString("mr-IN", { timeZone: "Asia/Kolkata" });
      history.unshift({
        id: Date.now(),
        fileName: fileName || "Excel",
        uploadedAt,
        count: rawRows.length,
        rawRows,
        rawLetterRows
      });
      if (history.length > 15) history = history.slice(0, 15);

      const content = Buffer.from(JSON.stringify({ rawRows, rawLetterRows, fileName, uploadedAt, history }), "utf-8").toString("base64");
      const body = { message: `Save Kotwal Excel data (${fileName || "data"})`, content, branch: BRANCH };
      if (sha) body.sha = sha;

      const saveRes = await ghFetch({ method: "PUT", body: JSON.stringify(body) }, token);
      if (!saveRes.ok) {
        const err = await saveRes.json().catch(() => ({}));
        throw new Error(err.message || "Failed to save on server");
      }
      return res.status(200).json({ ok: true });
    }

    return res.status(405).json({ ok: false, error: "Method not allowed" });
  } catch (err) {
    return res.status(500).json({ ok: false, error: err.message });
  }
}
