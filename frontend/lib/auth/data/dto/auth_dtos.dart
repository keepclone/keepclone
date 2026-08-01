import 'package:json_annotation/json_annotation.dart';

part '../../../_gen/auth/data/dto/auth_dtos.g.dart';

@JsonSerializable(fieldRename: FieldRename.snake)
class RegisterRequestDto {
  const RegisterRequestDto({required this.email, required this.password});

  factory RegisterRequestDto.fromJson(Map<String, dynamic> json) =>
      _$RegisterRequestDtoFromJson(json);

  final String email;
  final String password;

  Map<String, dynamic> toJson() => _$RegisterRequestDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class LoginRequestDto {
  const LoginRequestDto({
    required this.email,
    required this.password,
    required this.deviceId,
    this.deviceName,
  });

  factory LoginRequestDto.fromJson(Map<String, dynamic> json) =>
      _$LoginRequestDtoFromJson(json);

  final String email;
  final String password;
  final String deviceId;
  final String? deviceName;

  Map<String, dynamic> toJson() => _$LoginRequestDtoToJson(this);
}

@JsonSerializable(fieldRename: FieldRename.snake)
class LoginResponseDto {
  const LoginResponseDto({
    required this.token,
    required this.accountId,
    required this.deviceId,
  });

  factory LoginResponseDto.fromJson(Map<String, dynamic> json) =>
      _$LoginResponseDtoFromJson(json);

  /// Never expires; the device stays signed in until the token is revoked.
  final String token;
  final String accountId;
  final String deviceId;

  Map<String, dynamic> toJson() => _$LoginResponseDtoToJson(this);
}
