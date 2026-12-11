cask "pressviewer" do
  version "0.4.2"
  sha256 "ed58d734701c8d1de16aaaa4db0ecdeb9eb5ddd4c8d96bdf0a50302f3584dc07"

  url "https://github.com/atorresg/pressViewer/releases/download/v#{version}/pressViewer-#{version}.zip"
  name "pressViewer"
  desc "Quick Look preview and Finder thumbnails for archives"
  homepage "https://github.com/atorresg/pressViewer"

  depends_on macos: :sonoma

  app "pressViewer.app"

  # The app is signed ad-hoc, so drop the quarantine flag to avoid a Gatekeeper prompt.
  postflight_steps do
    run "/usr/bin/xattr",
        args: ["-dr", "com.apple.quarantine", "{{appdir}}/pressViewer.app"],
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
