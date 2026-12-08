import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/localization/app_language.dart';
import '../../../core/localization/locale_controller.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../generated/l10n/app_localizations.dart';
import '../data/auth_failure.dart';
import '../data/login_identifier.dart';
import '../state/auth_controller.dart';
import 'widgets/auth_scaffold.dart';
import 'widgets/auth_text_field.dart';
import 'widgets/login_hero.dart';

/// Customer sign-in, and the first screen a new install sees after the
/// permission pages.
///
/// An illustrated header, one line about the app, then a single field and
/// Continue. The field asks for a mobile number, and the code arrives by SMS;
/// "Use email instead" swaps it for an email address. The two are separate
/// accounts on the server, so a customer who has always signed in by email
/// keeps doing so to keep their orders. The API has no password, no registration and no
/// recovery: `POST /v1/auth/otp/request` creates the account on first
/// successful verification, so new and returning customers see the same
/// screen.
///
/// The language starts as English. "Change language" sits under the field for
/// anyone who wants another, instead of a language screen every new install
/// has to get past first.
class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _input = TextEditingController();

  AuthFailure? _failure;

  /// Email rather than the mobile number the field starts with.
  bool _byEmail = false;

  void _switchChannel() {
    FocusScope.of(context).unfocus();
    _formKey.currentState?.reset();
    _input.clear();
    setState(() {
      _byEmail = !_byEmail;
      _failure = null;
    });
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    setState(() => _failure = null);
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final LoginIdentifier? identifier = LoginIdentifier.tryParse(_input.text);
    if (identifier == null) return; // The validator already flagged it.

    final NavigatorState navigator = Navigator.of(context);
    final AuthFailure? failure =
        await context.read<AuthController>().requestCode(identifier);

    if (!mounted) return;
    if (failure != null) {
      setState(() => _failure = failure);
      return;
    }
    navigator.pushNamed(
      AppRoutes.otpVerification,
      arguments: OtpArgs(identifier: identifier),
    );
  }

  void _changeLanguage() {
    FocusScope.of(context).unfocus();
    // `false`: not first-run setup, so the picker has a back arrow and comes
    // back here once a language is chosen.
    Navigator.of(context).pushNamed(AppRoutes.language, arguments: false);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final AppLocalizations l10n = AppLocalizations.of(context);
    final bool isBusy = context.watch<AuthController>().isBusy;
    final AppLanguage language = context.watch<LocaleController>().language;
    final MediaQueryData media = MediaQuery.of(context);

    // The picture takes a little under half the screen, behind the status
    // bar too, and gives way on a short phone so the field stays in reach.
    final double heroHeight =
        (media.size.height * 0.45).clamp(220.0, 400.0) + media.padding.top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      // Light status bar icons over the dark picture.
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: theme.colorScheme.surface,
        resizeToAvoidBottomInset: true,
        body: GestureDetector(
          // Tapping the background dismisses the keyboard.
          onTap: () => FocusScope.of(context).unfocus(),
          behavior: HitTestBehavior.opaque,
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: Column(
              children: <Widget>[
                LoginHero(
                  height: heroHeight,
                  tagline: l10n.tagline,
                  topInset: media.padding.top,
                ),
                // The form sheet rides up over the bottom of the picture.
                Transform.translate(
                  offset: const Offset(0, -24),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surface,
                      borderRadius:
                          const BorderRadius.vertical(top: Radius.circular(28)),
                    ),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        24,
                        26,
                        24,
                        24 + media.padding.bottom,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Text(
                            l10n.loginHeadline,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 22),
                          _LabelledRule(text: l10n.loginOrSignUp),
                          const SizedBox(height: 18),
                          Form(
                            key: _formKey,
                            child: AutofillGroup(
                              child: AuthTextField(
                                // A fresh field per channel, so the keyboard
                                // and autofill change with it.
                                key: ValueKey<String>(
                                  _byEmail ? 'login-email' : 'login-phone',
                                ),
                                label: _byEmail
                                    ? l10n.emailLabel
                                    : l10n.mobileLabel,
                                controller: _input,
                                hint: _byEmail
                                    ? l10n.loginEmailHint
                                    : l10n.loginPhoneHint,
                                prefixIcon: _byEmail
                                    ? Icons.mail_outline_rounded
                                    : Icons.phone_iphone_rounded,
                                keyboardType: _byEmail
                                    ? TextInputType.emailAddress
                                    : TextInputType.phone,
                                // A pasted "+91 98765-43210" is fine: the
                                // identifier keeps only the ten digits.
                                inputFormatters: _byEmail
                                    ? null
                                    : <TextInputFormatter>[
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'[0-9+\s\-]'),
                                        ),
                                        LengthLimitingTextInputFormatter(16),
                                      ],
                                textInputAction: TextInputAction.done,
                                autofillHints: <String>[
                                  if (_byEmail)
                                    AutofillHints.email
                                  else
                                    AutofillHints.telephoneNumber,
                                ],
                                enabled: !isBusy,
                                validator: (String? value) {
                                  final LoginIdentifier? id =
                                      LoginIdentifier.tryParse(value);
                                  if (_byEmail) {
                                    return id != null && id.isEmail
                                        ? null
                                        : l10n.invalidEmail;
                                  }
                                  return id != null && id.isPhone
                                      ? null
                                      : l10n.invalidPhone;
                                },
                                onSubmitted: (_) => isBusy ? null : _submit(),
                                onChanged: (_) {
                                  if (_failure != null) {
                                    setState(() => _failure = null);
                                  }
                                },
                              ),
                            ),
                          ),
                          if (_failure != null) ...<Widget>[
                            const SizedBox(height: 14),
                            AuthErrorBanner(message: _failure!.message(l10n)),
                          ],
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton(
                              key: const ValueKey<String>('login-switch'),
                              onPressed: isBusy ? null : _switchChannel,
                              child: Text(
                                _byEmail
                                    ? l10n.useMobileInstead
                                    : l10n.useEmailInstead,
                              ),
                            ),
                          ),
                          _LanguageRow(
                            language: language,
                            action: l10n.changeLanguage,
                            onTap: isBusy ? null : _changeLanguage,
                          ),
                          const SizedBox(height: 14),
                          AuthSubmitButton(
                            label: l10n.continueLabel,
                            isBusy: isBusy,
                            onPressed: _submit,
                          ),
                          const SizedBox(height: 20),
                          _LegalNote(text: l10n.agreeToTermsOnContinue),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "—— Log in or sign up ——"
class _LabelledRule extends StatelessWidget {
  const _LabelledRule({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    // Equal rules either side, with the words capped so a long translation
    // wraps instead of pushing the rules away.
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints box) => Row(
        children: <Widget>[
          const Expanded(child: Divider()),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: box.maxWidth * 0.7),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          const Expanded(child: Divider()),
        ],
      ),
    );
  }
}

/// The current language, and the way to change it.
class _LanguageRow extends StatelessWidget {
  const _LanguageRow({
    required this.language,
    required this.action,
    required this.onTap,
  });

  final AppLanguage language;
  final String action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final Color accent = theme.brightness == Brightness.dark
        ? AppColors.greenLight
        : AppColors.greenDeep;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
        child: Row(
          children: <Widget>[
            Icon(Icons.translate_rounded, size: 20, color: accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                language.nativeName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textDirection: language.textDirection,
                style: theme.textTheme.bodyLarge
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                action,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: accent,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: 20, color: accent),
          ],
        ),
      ),
    );
  }
}

/// Implicit consent line. The API creates the account on first verification,
/// so this is the only point at which terms can reasonably be surfaced.
class _LegalNote extends StatelessWidget {
  const _LegalNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
