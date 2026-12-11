// Vercel Serverless Function: /api/upload
// Environment Variable required in Vercel Dashboard:
//   GITHUB_TOKEN = your Classic GitHub PAT (with `repo` scope)

export default async function handler(req, res) {
  if (req.method !== "POST") {
    return res.status(405).json({ ok: false, error: "Method not allowed" });
  }

  const token = process.env.GITHUB_TOKEN;
  if (!token) {
    return res.status(500).json({ ok: false, error: "GITHUB_TOKEN is not configured in Vercel Environment Variables." });
  }

  try {
    const { folder, name, content } = req.body || {};
    if (!name || !content) {
      return res.status(400).json({ ok: false, error: "Missing file name or content" });
    }

    const safeFolder = (folder || "General").replace(/[^a-zA-Z0-9_-]/g, "_");
    const safeName = name.replace(/[^a-zA-Z0-9._-]/g, "_");
    const ghPath = `uploads/${safeFolder}/${Date.now()}_${safeName}`;

    const ghRes = await fetch(`https://api.github.com/repos/emudracsc/index/contents/${encodeURI(ghPath)}`, {
      method: "PUT",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
        "User-Agent": "eMudra-CSC-Vercel",
      },
      body: JSON.stringify({
        message: `Upload ${name} to ${folder || "General"}`,
        content,
        branch: "main",
      }),
    });

    const data = await ghRes.json();
    if (!ghRes.ok) {
      return res.status(ghRes.status).json({ ok: false, error: data.message || "GitHub upload failed" });
    }

    return res.status(200).json({ ok: true, path: ghPath, url: data.content?.download_url || "" });
  } catch (err) {
    return res.status(500).json({ ok: false, error: err.message });
  }
}
