cask "pocketknife" do
  version "0.1.0"
  sha256 "REPLACE_WITH_SHA256"

  url "https://github.com/SambhavRijal/pocketknife/releases/download/v#{version}/Pocketknife-#{version}.zip"
  name "Pocketknife"
  desc "macOS menu bar utility with capture, Wi-Fi, cleaning, power, and system tools"
  homepage "https://github.com/SambhavRijal/pocketknife"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: :sonoma

  app "Pocketknife.app"

  postflight_steps do
    on_macos do
      run "/usr/bin/xattr",
          args: ["-dr", "com.apple.quarantine", "{{appdir}}/Pocketknife.app"],
          must_succeed: false
    end
  end

  zap trash: [
    "~/Library/Preferences/com.sambhavrijal.Pocketknife.plist",
    "~/Library/Application Support/Pocketknife",
    "~/Library/Caches/com.sambhavrijal.Pocketknife",
  ]
end
