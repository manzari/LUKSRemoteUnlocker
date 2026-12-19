# Test keys

`id_ed25519_fake_encrypted` is a throwaway SSH key for the key-import tests. It is public on purpose and protects nothing; never authorize it on a real server.

`setup_key_fake`, `host_code_fake.json` and `host_code_fake.qr.txt` are what `server/luks-unlock-setup device` showed in its self-test: a throwaway private key, the host code that names it, and that code as `qrencode -t ASCII` draws it. `make test-setup FIXTURES=1` writes them again.
