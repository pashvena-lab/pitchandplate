// Copies the Pitch & Plate website (one folder up) into www/ for the app.
const fs = require("fs"), path = require("path");
const src = path.join(__dirname, ".."), out = path.join(__dirname, "www");
fs.mkdirSync(out, { recursive: true });
["index.html", "manifest.webmanifest", "icon-192.png", "icon-512.png", "india-watch.png", "stream-bg.jpg", "yt.html"].forEach(f => {
  fs.copyFileSync(path.join(src, f), path.join(out, f));
  console.log("copied", f);
});
