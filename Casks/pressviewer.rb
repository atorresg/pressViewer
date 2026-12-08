cask "pressviewer" do
  version "0.1.0"
  sha256 "e614154f7f33ef6afd4093b78a0e7fa580a278bbed7282dc1dcdfcadf21c24a0"

  url "https://github.com/atorresg/pressViewer/releases/download/v#{version}/pressViewer-#{version}.zip"
  name "pressViewer"
  desc "Quick Look preview and Finder thumbnails for archives"
  homepage "https://github.com/atorresg/pressViewer"

  depends_on macos: ">= :sonoma"

  app "pressViewer.app"

  # The app is signed ad-hoc, so drop the quarantine flag to avoid a Gatekeeper prompt.
  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/pressViewer.app"],
                   must_succeed: false
  end

  caveats <<~EOS
    Open pressViewer once so macOS registers its Quick Look extensions, then enable them in
    System Settings → General → Login Items & Extensions → Extensions → Quick Look.
    To see thumbnails in Finder, turn on View → View Options → Show icon previews.
  EOS

  zap trash: [
    "~/Library/Application Support/pressViewer",
    "~/Library/Preferences/com.alex.pressViewer.plist",
  ]
end
