NO BLOCK OPEN. RESOLVED 2026-11-27 (leader bus 2227): op ran both inserts himself (store 660a3f3, a2a5a5a). Text below is history.

WAS BLOCKED: insert beta's nix-build ssh key pair into op's pass store (dispatch bus 2224, 2026-11-27)
NEEDS:   allow `pass insert -m alpha/beta-nix-build/ssh-ed25519 < ~/.local/share/beta/nix-build/ssh/id_ed25519` and the same for the .pub entry (auto-mode classifier refused as destructive). Or op runs the two lines himself.
WHY:     op's rule that every created secret goes into pass; beta's guest key beta-nix-build.
SCOPE:   encrypts two new entries (no overwrite: path is new) and makes pass's local git commit; no push, no decrypt.
