class OomaContact {
  const OomaContact({
    required this.id,
    required this.name,
    required this.phoneNumber,
    this.email,
    this.label,
  });

  final String id;
  final String name;
  final String phoneNumber;
  final String? email;
  final String? label;
}
