locals {
  # Existing state addresses are retained for teardown. Active deployment needs
  # managed key custody configured for both the durable key ring and connections.
  server_runtime_qualified = false
}
