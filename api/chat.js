// Vercel Serverless Function: /api/chat (MudraChat GitHub Backend)
// Uses Vercel Environment Variable: GITHUB_TOKEN

const REPO = "emudracsc/index";
const BRANCH = "main";
const ADMIN_PASS = process.env.ADMIN_PASS || "admin@123";
const CHANNELS_PATH = "mudrachat/channels.json";

const DEFAULT_CHANNELS = [
  { id: "saved", name: "Saved Messages", sub: "वैयक्तिक फाईल्स व नोट्स", icon: "fa-bookmark" },
  { id: "aadhaar", name: "आधार सेवा", sub: "SOP, फॉर्म १/३/५, डॉक्युमेंट्स", icon: "fa-fingerprint" },
  { id: "revenue", name: "महसूल / ७/१२", sub: "दाखले, फेरफार, प्रतिज्ञापत्र", icon: "fa-landmark" },
  { id: "emudra", name: "eMudra DSC", sub: "DSC फॉर्म्स व प्रिंट्स", icon: "fa-signature" },
  { id: "election", name: "निवडणूक / ERO", sub: "फॉर्म १२, सुनावणी, अहवाल", icon: "fa-check-to-slot" },
  { id: "general", name: "सामान्य (General)", sub: "इतर सर्व फाईल्स", icon: "fa-folder" },
];

function sanitizeIcon(icon) {
  const s = String(icon || "").trim();
  return /^fa-[a-z0-9-]+$/.test(s) ? s : "fa-folder";
}

function makeChannelId(name, existing) {
  const used = new Set(existing.map((c) => c.id));
  const ascii = String(name || "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 32);
  let base = ascii || `cat_${Date.now()}`;
  let candidate = base;
  let n = 2;
  while (used.has(candidate)) {
    candidate = `${base}_${n++}`;
  }
  return candidate;
}

async function getChannels(token) {
  const res = await ghFetch(`${CHANNELS_PATH}?ref=${BRANCH}`, { method: "GET" }, token);
  if (res.status === 404) return { channels: DEFAULT_CHANNELS.map((c) => ({ ...c })), sha: null };
  if (!res.ok) throw new Error("Failed to read categories");
  const data = await res.json();
  const decoded = Buffer.from(data.content, "base64").toString("utf-8");
  const parsed = JSON.parse(decoded || "[]");
  const channels = Array.isArray(parsed) && parsed.length > 0 ? parsed : DEFAULT_CHANNELS.map((c) => ({ ...c }));
  return { channels, sha: data.sha };
}

async function saveChannels(channels, sha, token, commitMsg) {
  await saveChannelMessages(CHANNELS_PATH, channels, sha, token, commitMsg);
}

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
    const action = ((req.query && req.query.action) || (req.body && req.body.action) || "").toString();

    if (action === "channels" || action === "save_channel") {
      if (req.method === "GET") {
        const { channels } = await getChannels(token);
        return res.status(200).json({ ok: true, channels });
      }

      if (req.method === "POST") {
        const { mode, id, name, sub, icon } = req.body || {};
        const cleanName = String(name || "").trim().slice(0, 60);
        const cleanSub = String(sub || "").trim().slice(0, 80);
        const cleanIcon = sanitizeIcon(icon);
        if (!cleanName) {
          return res.status(400).json({ ok: false, error: "Category name is required" });
        }

        const { channels, sha } = await getChannels(token);
        let targetChannel = null;

        if (mode === "edit") {
          const cleanId = String(id || "").trim();
          const idx = channels.findIndex((c) => c.id === cleanId);
          if (idx === -1) {
            return res.status(404).json({ ok: false, error: "Category not found" });
          }
          channels[idx] = { ...channels[idx], name: cleanName, sub: cleanSub, icon: cleanIcon };
          targetChannel = channels[idx];
          await saveChannels(channels, sha, token, `MudraChat: edit category ${cleanId}`);
        } else {
          const newId = makeChannelId(cleanName, channels);
          targetChannel = { id: newId, name: cleanName, sub: cleanSub || "कस्टम कॅटेगरी", icon: cleanIcon };
          channels.push(targetChannel);
          await saveChannels(channels, sha, token, `MudraChat: add category ${newId}`);
        }

        return res.status(200).json({ ok: true, channel: targetChannel, channels });
      }

      if (req.method === "DELETE") {
        const pass = req.headers["x-admin-password"] || "";
        if (pass !== ADMIN_PASS) {
          return res.status(401).json({ ok: false, error: "Admin password required" });
        }
        const delId = String((req.query && req.query.id) || "").trim();
        if (!delId || delId === "saved") {
          return res.status(400).json({ ok: false, error: "This category cannot be deleted" });
        }
        const { channels, sha } = await getChannels(token);
        const filtered = channels.filter((c) => c.id !== delId);
        if (filtered.length === channels.length) {
          return res.status(404).json({ ok: false, error: "Category not found" });
        }
        await saveChannels(filtered, sha, token, `MudraChat: remove category ${delId}`);
        return res.status(200).json({ ok: true, channels: filtered });
      }

      return res.status(405).json({ ok: false, error: "Method not allowed" });
    }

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
