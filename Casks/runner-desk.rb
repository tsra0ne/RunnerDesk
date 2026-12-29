cask "runner-desk" do
  version "1.0.0"
  sha256 "cfc53248a49124b02f145382390ae8db02c48ee16e1b688038fd25edddcc61e0"

  url "https://github.com/tsra0ne/RunnerDesk/releases/download/v#{version}/RunnerDesk-macos-universal.zip"
  name "Runner Desk"
  desc "Set up and monitor self-hosted GitHub Actions runners"
  homepage "https://tsra0ne.github.io/RunnerDesk/"

  depends_on formula: "gh"
  depends_on macos: :sonoma

  app "RunnerDesk.app", target: "Runner Desk.app"
end
