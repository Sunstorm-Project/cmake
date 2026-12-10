# CMake 4.3.1 testing

The SVR4 package installed with pkgadd on Solaris 7 SPARC in QEMU and passed pkgchk. Configured a native C project, built it with GNU Make and GCC 15.3.0, and ran the executable. Solaris 7 lacks the kstat command queried during configuration, which emitted diagnostics and completed.
