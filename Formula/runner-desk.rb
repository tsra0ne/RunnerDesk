class RunnerDesk < Formula
  desc "Set up and monitor self-hosted GitHub Actions runners"
  homepage "https://tsra0ne.github.io/RunnerDesk/"
  url "https://github.com/tsra0ne/RunnerDesk/releases/download/v1.0.0/RunnerDesk-source.tar.gz"
  version "1.0.0"
  sha256 "a256001a8af260722c652953ea53d4ffae6a14783a415bf44851a8f17c933617"
  license "MIT"

  depends_on "gh"
  depends_on macos: :sonoma
  depends_on xcode: ["16.0", :build]

  def install
    system "xcodebuild", "-project", "RunnerDesk.xcodeproj", "-scheme", "RunnerDesk",
           "-configuration", "Release", "-destination", "generic/platform=macOS",
           "-derivedDataPath", buildpath/"DerivedData",
           "ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO", "CODE_SIGN_IDENTITY=-"
    prefix.install buildpath/"DerivedData/Build/Products/Release/RunnerDesk.app"
    (bin/"runner-desk").write <<~SH
      #!/bin/sh
      exec /usr/bin/open "#{opt_prefix}/RunnerDesk.app" "$@"
    SH
  end

  def caveats
    <<~EOS
      Open Runner Desk with:
        runner-desk
      Sign GitHub CLI in with:
        gh auth login --hostname github.com
    EOS
  end

  test do
    app = prefix/"RunnerDesk.app"
    assert_path_exists app/"Contents/MacOS/RunnerDesk"
    assert_equal version.to_s,
                 shell_output("/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' '#{app}/Contents/Info.plist'").strip
  end
end
