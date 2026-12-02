class Panic < Formula
  desc "One-step hide-and-lock kill-switch for macOS"
  homepage "https://github.com/Di-kairos/paranoid-tools"
  url "https://github.com/Di-kairos/paranoid-tools/archive/refs/tags/panic-v0.1.20.tar.gz"
  sha256 "158eb20a04d5b885038995029dcd959c0f74a80659280a3cb1628fc51fbdc4b3"
  license "MIT"

  def install
    bin.install "panic/panic"
  end

  test do
    assert_match "panic", shell_output("#{bin}/panic version")
  end
end
