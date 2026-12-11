// ============================================================================
// Google Apps Script for eMudra CSC Google Drive Vault (15 GB Free)
// Setup:
// 1. Go to https://script.google.com -> New Project -> Paste this code
// 2. Click Deploy -> New deployment -> Type: Web app
// 3. Execute as: Me | Who has access: Anyone -> Deploy & Copy Web App URL
// 4. Paste that URL into GDRIVE_WEBAPP_URL in js/upload-vault.js
// ============================================================================

const ROOT_FOLDER_NAME = "eMudra_CSC_Vault";
const ADMIN_PASS = "admin@123";

function getRootFolder() {
  const folders = DriveApp.getFoldersByName(ROOT_FOLDER_NAME);
  return folders.hasNext() ? folders.next() : DriveApp.createFolder(ROOT_FOLDER_NAME);
}

function getOrCreateSubFolder(root, name) {
  const folders = root.getFoldersByName(name);
  return folders.hasNext() ? folders.next() : root.createFolder(name);
}

function doGet(e) {
  const action = (e.parameter.action || "list").toString();

  if (action === "delete") {
    const pass = (e.parameter.pass || "").toString();
    if (pass !== ADMIN_PASS) {
      return ContentService.createTextOutput(JSON.stringify({ ok: false, error: "Unauthorized" }))
        .setMimeType(ContentService.MimeType.JSON);
    }
    const fileId = e.parameter.id;
    DriveApp.getFileById(fileId).setTrashed(true);
    return ContentService.createTextOutput(JSON.stringify({ ok: true }))
      .setMimeType(ContentService.MimeType.JSON);
  }

  // Default: list all files across subfolders
  const root = getRootFolder();
  const result = [];
  const subFolders = root.getFolders();
  while (subFolders.hasNext()) {
    const sf = subFolders.next();
    const files = sf.getFiles();
    while (files.hasNext()) {
      const f = files.next();
      result.push({
        id: f.getId(),
        name: f.getName(),
        title: f.getName(),
        description: f.getDescription() || "",
        folder: sf.getName(),
        size: f.getSize(),
        date: Utilities.formatDate(f.getDateCreated(), "Asia/Kolkata", "dd/MM/yyyy HH:mm"),
        url: f.getUrl(),
        downloadUrl: "https://drive.google.com/uc?export=download&id=" + f.getId()
      });
    }
  }

  return ContentService.createTextOutput(JSON.stringify({ ok: true, files: result }))
    .setMimeType(ContentService.MimeType.JSON);
}

function doPost(e) {
  const data = JSON.parse(e.postData.contents);
  const root = getRootFolder();
  const sub = getOrCreateSubFolder(root, data.folder || "सामान्य (General)");

  const bytes = Utilities.base64Decode(data.base64);
  const blob = Utilities.newBlob(bytes, data.mimeType || "application/octet-stream", data.title || data.name);
  const file = sub.createFile(blob);
  if (data.description) file.setDescription(data.description);
  file.setSharing(DriveApp.Access.ANYONE_WITH_LINK, DriveApp.Permission.VIEW);

  return ContentService.createTextOutput(JSON.stringify({ ok: true, id: file.getId(), url: file.getUrl() }))
    .setMimeType(ContentService.MimeType.JSON);
}
