/// What can be said about a server address from the text alone, before
/// anything is sent to it.
///
/// **The one rule this slice decides**, and a named exception to "no
/// rule in Dart": it is a caution about text a person has typed, not a
/// decision about the account. The core has no verdict for it — no
/// command answers one — and what a server may be spoken to at all
/// stays ADR-0042's. Anything this cannot answer goes to the core
/// rather than growing a case here.
library;

/// The verdict on an address as it stands.
enum AddressVerdict {
  /// Nothing has been typed yet.
  empty,

  /// Not an address anything can be sent to.
  unusable,

  /// Plain `http://` to a host that is neither this machine nor this
  /// network: the one case the caution is for.
  cleartextElsewhere,

  /// Nothing to say about it.
  fine,
}

/// Classifies `typed` as it stands, whitespace around it ignored.
AddressVerdict verdictOn(String typed) {
  final address = Uri.tryParse(typed.trim());
  if (typed.trim().isEmpty) {
    return AddressVerdict.empty;
  }
  if (address == null || address.host.isEmpty) {
    return AddressVerdict.unusable;
  }
  return switch (address.scheme) {
    'https' => AddressVerdict.fine,
    'http' when isLocalHost(address.host) => AddressVerdict.fine,
    'http' => AddressVerdict.cleartextElsewhere,
    _ => AddressVerdict.unusable,
  };
}

/// Whether the host is on this machine or on a network the person is
/// plausibly sitting in: loopback, RFC1918, link-local and `localhost`.
///
/// Loopback alone would warn on every homelab address, which teaches
/// people to scroll past the caution.
bool isLocalHost(String host) {
  // A trailing dot is a fully qualified name and the same host:
  // `localhost.` resolves exactly as `localhost` does.
  final name = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (name == 'localhost' || name.endsWith('.localhost')) {
    return true;
  }
  // `.local` is mDNS (RFC 6762): a name that only resolves on the link
  // the device is on, which is what a homelab server answers to.
  if (name.endsWith('.local')) {
    return true;
  }
  final octets = _ipv4Octets(name);
  return octets == null ? _isLocalV6(name) : _isLocalV4(octets);
}

/// The four octets, or `null` for a host that is not a dotted quad.
List<int>? _ipv4Octets(String host) {
  final parts = host.split('.');
  if (parts.length != 4) {
    return null;
  }
  final octets = <int>[];
  for (final part in parts) {
    final octet = int.tryParse(part);
    if (octet == null || octet < 0 || octet > 255) {
      return null;
    }
    octets.add(octet);
  }
  return octets;
}

bool _isLocalV4(List<int> octets) {
  final [first, second, ...] = octets;
  return first == 127 ||
      first == 10 ||
      (first == 172 && second >= 16 && second < 32) ||
      (first == 192 && second == 168) ||
      (first == 169 && second == 254);
}

/// `::1`; `fe80::/10`, whose first group runs `fe80`–`febf`; and
/// `fc00::/7`, the unique local addresses a private network is numbered
/// out of, whose first group runs `fc00`–`fdff`.
bool _isLocalV6(String host) {
  if (!host.contains(':')) {
    return false;
  }
  if (host == '::1') {
    return true;
  }
  final group = int.tryParse(host.split(':').first, radix: 16);
  if (group == null) {
    return false;
  }
  return (group >= 0xfe80 && group <= 0xfebf) ||
      (group >= 0xfc00 && group <= 0xfdff);
}
