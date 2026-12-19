cask "noodle" do
  version "26.12.9"
  sha256 "39c3fa3fa8830805708f244cb36073a14d58c64e3932a1720d6e2779b73bea72" # set by update-cask.sh

  url "https://github.com/ansumanshah/noodle/releases/download/v#{version}/Noodle-#{version}.dmg"
  name "Noodle"
  desc "Docker-compatible container runtime and local models"
  homepage "https://getnoodle.dev/"

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :tahoe

  app "Noodle.app"
  binary "#{appdir}/Noodle.app/Contents/Helpers/noodle"

  uninstall quit: "dev.getnoodle.Noodle"

  zap trash: [
    "~/.noodle",
    "~/Library/Application Support/Noodle",
    "~/Library/LaunchAgents/dev.getnoodle.noodled.plist",
    "~/Library/LaunchAgents/dev.getnoodle.runners.plist",
    "~/Library/Preferences/dev.getnoodle.Noodle.plist",
  ]

  caveats <<~EOS
    Before removing Noodle, run `noodle uninstall` to stop the daemon and remove its
    login item. Add `--delete-data --yes` to also delete containers and images.
  EOS
end
