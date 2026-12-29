const download = document.querySelector("#download");
const releaseNote = document.querySelector("#release-note");
const copy = document.querySelector("#copy");
const command = document.querySelector("#brew-command");
const releaseBase = "https://github.com/tsra0ne/RunnerDesk/releases/";
const appArchive = "RunnerDesk-macos-universal.zip";
const sourceArchive = "RunnerDesk-source.tar.gz";

async function showDownload() {
  try {
    const response = await fetch("https://api.github.com/repos/tsra0ne/RunnerDesk/releases/latest");
    if (!response.ok) return;
    const release = await response.json();
    if (!/^v\d+\.\d+\.\d+$/.test(release.tag_name)) return;

    const base = releaseBase + "download/" + release.tag_name + "/";
    const archive = [appArchive, sourceArchive].find(name =>
      release.assets.some(asset => asset.name === name && asset.browser_download_url === base + name)
    );
    if (!archive) return;

    const isApp = archive === appArchive;
    download.href = base + archive;
    download.textContent = isApp ? "Download for macOS" : "Download Source";
    releaseNote.textContent = "Version " + release.tag_name.slice(1) +
      (isApp ? " · Universal macOS app" : " · Build with Xcode or Homebrew");
  } catch {
    // The Releases link remains usable if the public API is temporarily unavailable.
  }
}

if (navigator.clipboard) {
  copy.hidden = false;
  copy.addEventListener("click", async () => {
    try {
      await navigator.clipboard.writeText(command.textContent.trim());
      copy.textContent = "Copied";
      window.setTimeout(() => { copy.textContent = "Copy"; }, 2000);
    } catch {
      copy.textContent = "Select to copy";
    }
  });
}

showDownload();
