Test-only TLS material for test/sync/gitlab_client_test.dart (never used by the app).

- ca.pem / ca.der: "Overdue Test Root CA"
- server.pem / server.key: localhost + 127.0.0.1, signed by that CA
- other_ca.pem: an unrelated authority

All valid until 2126. Regenerate with openssl if needed.
