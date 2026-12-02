class Ghostdraft < Formula
  desc "Ephemeral scratch draft on macOS, kept in a RAM disk not on-disk temp"
  homepage "https://github.com/Di-kairos/paranoid-tools"
  url "https://github.com/Di-kairos/paranoid-tools/archive/refs/tags/ghostdraft-v0.1.24.tar.gz"
  sha256 "9afd7f505c44737c4fde47813ed2620b4d1df044bb9e3dafa07cbcc693144cd8"
  license "MIT"

  def install
    bin.install "ghostdraft/ghostdraft"
  end

  test do
    assert_match "ghostdraft", shell_output("#{bin}/ghostdraft version")
  end
end
