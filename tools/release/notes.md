Mori for Linux (x86-64 and arm64, glibc 2.28 or newer) and macOS 15 or newer (Apple silicon). On Windows, use
the Linux x86-64 archive in WSL 2.

Unpack the archive for your platform and put `mori` on your `PATH`. `mori build`, and programs that call C, need a
C compiler; `mori add` needs git. `SHA256SUMS` has each archive's checksum.

The CLI includes GNU MP under LGPLv3. The **Source code** download contains this version of Mori,
the dependency lockfile and instructions in `docs/releasing.md` for relinking with a modified
GMP. The matching library source is attached here as `gmp-6.3.0.tar.xz`.

The macOS binary is not notarized. If a browser downloaded it, macOS refuses to run it until you
run `xattr -d com.apple.quarantine mori`; one that `curl` downloaded runs as it is.
