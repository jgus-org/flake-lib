# Making IPV6_V6ONLY=True setsockopt calls no-ops lets an AF_INET6 [::] listener serve both families. asyncio and waitress set that flag by default, which otherwise makes [::] listeners IPv6-only.
#
# The closure cells keep fresh re-imports from resolving names the module stopped defining.
let
  interpose = ''
    def _flake_lib_install_dual_stack_ipv6():
        import socket

        orig = socket.socket.setsockopt
        ipv6, v6only = socket.IPPROTO_IPV6, socket.IPV6_V6ONLY

        def setsockopt(self, level, optname, value, *a, **kw):
            if level == ipv6 and optname == v6only and value:
                return
            return orig(self, level, optname, value, *a, **kw)

        socket.socket.setsockopt = setsockopt

    _flake_lib_install_dual_stack_ipv6()
    del _flake_lib_install_dual_stack_ipv6
  '';
in
{
  # A directory holding a sitecustomize.py, for a PYTHONPATH the consumer controls (a launcher's pythonPath, an environment's PYTHONPATH).
  site = pkgs: pkgs.writeTextDir "sitecustomize.py" interpose;

  # Appending (not prepending) avoids conflicts with `from __future__` imports at the top of the file.
  withPackage =
    { initFile, package }:
    package.overrideAttrs (old: {
      postPatch =
        (old.postPatch or "")
        + ''
          mkdir -p "$(dirname ${initFile})"
          cat <<'FLAKE_LIB_DUAL_STACK_IPV6_EOF' >> ${initFile}
        ''
        + "\n"
        + interpose
        + ''
          FLAKE_LIB_DUAL_STACK_IPV6_EOF
        '';
    });
}
