// Vercel Serverless Function: /api/chat (MudraChat GitHub Backend)
// Uses Vercel Environment Variable: GITHUB_TOKEN

const REPO = "emudracsc/index";
const BRANCH = "main";
const ADMIN_PASS = process.env.ADMIN_PASS || "admin@123";

async function ghFetch(path, options = {}, token) {
  return fetch(`https://api.github.com/repos/${REPO}/contents/${encodeURI(path)}`, {
    ...options,
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
      "User-Agent": "MudraChat-Vercel",
      ...(options.headers || {}),
    },
  });
}

async function getChannelMessages(channel, token) {
  const safeCh = channel.replace(/[^a-zA-Z0-9_-]/g, "_");
  const filePath = `mudrachat/${safeCh}.json`;
  const res = await ghFetch(`${filePath}?ref=${BRANCH}`, { method: "GET" }, token);
  if (res.status === 404) return { messages: [], sha: null, filePath };
  if (!res.ok) throw new Error("Failed to read chat channel");
  const data = await res.json();
  const decoded = Buffer.from(data.content, "base64").toString("utf-8");
  return { messages: JSON.parse(decoded || "[]"), sha: data.sha, filePath };
}

async function saveChannelMessages(filePath, messages, sha, token, commitMsg) {
  const content = Buffer.from(JSON.stringify(messages, null, 2), "utf-8").toString("base64");
  const body = { message: commitMsg, content, branch: BRANCH };
  if (sha) body.sha = sha;
  const res = await ghFetch(filePath, { method: "PUT", body: JSON.stringify(body) }, token);
  if (!res.ok) {
    const err = await res.json().catch(() => ({}));
    throw new Error(err.message || "Failed to save chat");
  }
}

export default async function handler(req, res) {
  const token = process.env.GITHUB_TOKEN;
  if (!token) {
    return res.status(500).json({ ok: false, error: "GITHUB_TOKEN is not configured in Vercel." });
  }

  try {
    const channel = ((req.query && req.query.channel) || (req.body && req.body.channel) || "saved").toString();

    if (req.method === "GET") {
      const { messages } = await getChannelMessages(channel, token);
      return res.status(200).json({ ok: true, messages });
    }

    if (req.method === "POST") {
      const { text, fileName, fileBase64, fileSize, fileType } = req.body || {};
      if (!text && !fileName) {
        return res.status(400).json({ ok: false, error: "Message or file is required" });
      }

      let fileUrl = "";
      if (fileName && fileBase64) {
        const safeCh = channel.replace(/[^a-zA-Z0-9_-]/g, "_");
        const safeName = fileName.replace(/[^a-zA-Z0-9._-]/g, "_");
        const fPath = `mudrachat_files/${safeCh}/${Date.now()}_${safeName}`;
        const fRes = await ghFetch(fPath, {
          method: "PUT",
          body: JSON.stringify({
            message: `MudraChat file: ${safeName}`,
            content: fileBase64,
            branch: BRANCH,
          }),
        }, token);
        const fData = await fRes.json();
        if (!fRes.ok) throw new Error(fData.message || "File upload failed");
        fileUrl = fData.content?.download_url || "";
      }

      const { messages, sha, filePath } = await getChannelMessages(channel, token);
      const newMsg = {
        id: Date.now(),
        text: text || "",
        fileName: fileName || "",
        fileUrl,
        fileSize: fileSize || 0,
        fileType: fileType || "",
        time: new Date().toLocaleString("mr-IN", { timeZone: "Asia/Kolkata" }),
      };
      messages.push(newMsg);
      await saveChannelMessages(filePath, messages, sha, token, `MudraChat: new message in ${channel}`);
      return res.status(200).json({ ok: true, message: newMsg });
    }

    if (req.method === "DELETE") {
      const pass = req.headers["x-admin-password"] || "";
      if (pass !== ADMIN_PASS) {
        return res.status(401).json({ ok: false, error: "Admin password required" });
      }
      const msgId = Number(req.query.id);
      const { messages, sha, filePath } = await getChannelMessages(channel, token);
      const filtered = messages.filter((m) => m.id !== msgId);
      await saveChannelMessages(filePath, filtered, sha, token, `MudraChat: delete message ${msgId}`);
      return res.status(200).json({ ok: true });
    }

    return res.status(405).json({ ok: false, error: "Method not allowed" });
  } catch (err) {
    return res.status(500).json({ ok: false, error: err.message });
  }
}
