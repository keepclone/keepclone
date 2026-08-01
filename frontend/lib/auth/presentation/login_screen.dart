import 'package:flutter/material.dart';

import '../../core/network/api_client.dart';
import '../domain/auth_service.dart';

/// Sign-in gate shown when there is no stored session.
///
/// Asks for the server address as well as credentials: this is self-hosted
/// software, so there is no default host to assume.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key, required this.authService});

  final AuthService authService;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _serverUrlController = TextEditingController(
    text: 'http://localhost:8080',
  );
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _createAccount = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _serverUrlController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    final serverUrl = Uri.parse(_serverUrlController.text.trim());
    final email = _emailController.text.trim();
    final password = _passwordController.text;

    try {
      if (_createAccount) {
        await widget.authService.register(
          serverUrl: serverUrl,
          email: email,
          password: password,
        );
      } else {
        await widget.authService.login(
          serverUrl: serverUrl,
          email: email,
          password: password,
        );
      }
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _messageFor(error);
      });
      return;
    }
    // On success the session listenable swaps this screen out, so there is
    // nothing to do here -- and no setState on a widget about to be disposed.
  }

  String _messageFor(ApiException exception) => switch (exception.error) {
    'invalid_credentials' => 'That email and password do not match.',
    'email_already_registered' =>
      'That email is already registered. Try signing in instead.',
    _ => exception.message,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('KeepClone', style: theme.textTheme.headlineMedium),
                  const SizedBox(height: 8),
                  Text(
                    'Sign in to sync your notes across your devices.',
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _serverUrlController,
                    decoration: const InputDecoration(
                      labelText: 'Server address',
                      hintText: 'http://192.168.1.10:8080',
                    ),
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    validator: _validateServerUrl,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _emailController,
                    decoration: const InputDecoration(labelText: 'Email'),
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    textCapitalization: TextCapitalization.none,
                    validator: (value) =>
                        (value == null || value.trim().isEmpty)
                        ? 'Enter your email'
                        : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _passwordController,
                    decoration: const InputDecoration(labelText: 'Password'),
                    obscureText: true,
                    onFieldSubmitted: (_) => _busy ? null : _submit(),
                    validator: (value) => (value == null || value.isEmpty)
                        ? 'Enter your password'
                        : null,
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    value: _createAccount,
                    onChanged: _busy
                        ? null
                        : (value) =>
                              setState(() => _createAccount = value ?? false),
                    title: const Text('Create a new account'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: _busy
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(_createAccount ? 'Create account' : 'Sign in'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String? _validateServerUrl(String? value) {
    final text = value?.trim() ?? '';
    if (text.isEmpty) return 'Enter your server address';

    final uri = Uri.tryParse(text);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Enter a full address, including http:// or https://';
    }
    return null;
  }
}
