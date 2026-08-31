# Router-side state that the package expects

The package never changes Keenetic firmware settings. Keep this small checklist
with the recovery archive:

- The dedicated `NFQWS` connection policy uses only the direct ISP connection.
- Automatic addition of new connections to that policy is disabled.
- The isolated guest/TV Wi-Fi segment is assigned to `NFQWS`.
- The main home segment remains on its normal direct policy.
- No TV or guest clients remain assigned to an obsolete VPN-only policy.

If Entware alone is reinstalled, these router-side settings normally remain in
KeeneticOS and only the `.ipk` plus the saved snapshot need to be restored.
