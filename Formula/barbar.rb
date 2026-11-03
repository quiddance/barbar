class Barbar < Formula
  desc "Native macOS status bar with asynchronous Lua plugins"
  homepage "https://github.com/nick-skriabin/barbar"
  head "https://github.com/nick-skriabin/barbar.git", branch: "main"
  license "MIT"

  depends_on "rust" => :build
  depends_on :macos
  depends_on macos: :ventura

  def install
    ENV["MACOSX_DEPLOYMENT_TARGET"] = "13.0"
    system "cargo", "install", *std_cargo_args
  end

  service do
    run [opt_bin/"barbar", "run"]
    keep_alive successful_exit: false
    log_path var/"log/barbar.log"
    error_log_path var/"log/barbar.log"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/barbar --version") unless build.head?
    assert_match "barbar", shell_output("#{bin}/barbar --version")
  end
end
