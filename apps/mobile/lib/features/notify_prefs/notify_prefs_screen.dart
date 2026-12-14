import 'dart:async';

import 'package:factory_finder/core/api/api_client.dart';
import 'package:factory_finder/core/i18n/error_messages.dart';
import 'package:factory_finder/core/i18n/tr.dart';
import 'package:factory_finder/core/providers.dart';
import 'package:factory_finder/core/theme/app_theme.dart';
import 'package:factory_finder/core/widgets/widgets.dart';
import 'package:factory_finder/features/notify_prefs/notify_prefs_models.dart';
import 'package:factory_finder/features/notify_prefs/notify_prefs_repository.dart';
import 'package:factory_finder/features/notify_prefs/push_registration.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class NotifyPrefsScreen extends ConsumerStatefulWidget {
  const NotifyPrefsScreen({super.key});

  @override
  ConsumerState<NotifyPrefsScreen> createState() => _NotifyPrefsScreenState();
}

class _NotifyPrefsScreenState extends ConsumerState<NotifyPrefsScreen> {
  final TextEditingController _email = TextEditingController();
  NotifyPrefs? _draft;
  bool _loading = true;
  String? _loadError;
  bool _saving = false;
  String? _saveErrorKey;
  String? _saveErrorText;
  bool _saved = false;
  String? _emailErrorKey;
  bool _enablingPush = false;

  final TextEditingController _code = TextEditingController();
  String _baseline = '';
  String? _codeErrorKey;
  bool _verifying = false;
  bool _resending = false;
  DateTime? _lastSent;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _code.dispose();
    _email.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final p = await ref.read(notifyPrefsRepositoryProvider).get();
      if (!mounted) return;
      setState(() {
        _draft = p;
        _email.text = p.email ?? '';
        _baseline = p.email ?? '';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = localizedError(context, e);
        _loading = false;
      });
    }
  }

  void _update(NotifyPrefs next) => setState(() {
        _draft = next;
        _saved = false;
      });

  Future<void> _pickTime({required bool start}) async {
    final d = _draft;
    if (d == null) return;
    final cur = parseHhmm(start ? d.quietStart : d.quietEnd) ??
        (hour: start ? 22 : 7, minute: 0);
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: cur.hour, minute: cur.minute),
    );
    if (picked == null || !mounted) return;
    final s = formatHhmm(picked.hour, picked.minute);
    _update(start ? d.copyWith(quietStart: s) : d.copyWith(quietEnd: s));
  }

  Future<void> _save() async {
    final d = _draft;
    if (d == null) return;
    final emailErr = validateDigestEmail(_email.text);
    if (emailErr != null) {
      setState(() => _emailErrorKey = emailErr);
      return;
    }
    setState(() {
      _emailErrorKey = null;
      _saving = true;
      _saveErrorKey = null;
      _saveErrorText = null;
      _saved = false;
    });
    try {
      final toSend = digestEmailToSend(input: _email.text, baseline: _baseline);
      final saved = await ref
          .read(notifyPrefsRepositoryProvider)
          .save(d, digestEmail: toSend);
      if (!mounted) return;
      setState(() {
        _draft = saved;
        _email.text = saved.email ?? '';
        _baseline = saved.email ?? '';
        _saving = false;
        _saved = true;
        _codeErrorKey = null;
      });
      if (toSend != null && toSend.isNotEmpty && saved.digestEmailPending != null) {
        _startCooldown();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        if (e is ApiException && e.isUnauthorized) {
          _saveErrorKey = 'notifyprefs.login_required';
        } else if (e is ApiException && e.status == 429) {
          _saveErrorKey = digestEmailErrorKey(e);
        } else {
          _saveErrorKey = 'notifyprefs.save_failed';
          _saveErrorText = localizedError(context, e);
        }
      });
    }
  }

  void _snack(String text) {
    final m = ScaffoldMessenger.of(context);
    m.clearSnackBars();
    m.showSnackBar(SnackBar(content: Text(text)));
  }

  void _startCooldown() {
    _lastSent = DateTime.now();
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (resendCooldownRemaining(_lastSent, DateTime.now()) == 0) t.cancel();
      setState(() {});
    });
  }

  Future<void> _verify() async {
    if (_verifying) return;
    if (!isValidVerificationCode(_code.text)) {
      setState(() => _codeErrorKey = 'notifyprefs.err_code_format');
      return;
    }
    setState(() {
      _verifying = true;
      _codeErrorKey = null;
    });
    try {
      final p = await ref.read(notifyPrefsRepositoryProvider).verifyEmail(_code.text);
      if (!mounted) return;
      _tick?.cancel();
      setState(() {
        _draft = _draft?.copyWith(
          email: p.email,
          digestEmailVerified: p.digestEmailVerified,
          clearPending: true,
        );
        _email.text = p.email ?? '';
        _baseline = p.email ?? '';
        _code.clear();
        _verifying = false;
        _lastSent = null;
      });
      _snack(context.tr('notifyprefs.verified_ok'));
    } catch (e) {
      if (!mounted) return;
      final key = digestEmailErrorKey(e);
      setState(() {
        _verifying = false;
        _codeErrorKey = key;
      });
      _snack(context.tr(key));
    }
  }

  Future<void> _resend() async {
    if (_resending || resendCooldownRemaining(_lastSent, DateTime.now()) > 0) return;
    setState(() => _resending = true);
    try {
      await ref.read(notifyPrefsRepositoryProvider).resendCode();
      if (!mounted) return;
      setState(() {
        _resending = false;
        _codeErrorKey = null;
      });
      _startCooldown();
      _snack(context.tr('notifyprefs.code_sent'));
    } catch (e) {
      if (!mounted) return;
      setState(() => _resending = false);
      _snack(context.tr(digestEmailErrorKey(e)));
    }
  }

  /// User-triggered only: this is the single place the OS push permission
  /// dialog is shown from the UI (never at startup).
  Future<void> _enablePush() async {
    if (_enablingPush) return;
    setState(() => _enablingPush = true);
    var perm = PushPermission.unknown;
    try {
      perm = await ref
          .read(pushRegistrationProvider)
          .enablePush(locale: ref.read(localeProvider).languageCode);
    } catch (_) {
      // Best effort: push must never break settings.
      perm = PushPermission.unknown;
    }
    if (!mounted) return;
    ref.read(pushPermissionProvider.notifier).state = perm;
    setState(() => _enablingPush = false);
    _snack(context.tr(
      perm == PushPermission.granted
          ? 'notifyprefs.push_enable_ok'
          : perm == PushPermission.denied
              ? 'notifyprefs.push_denied'
              : 'notifyprefs.push_unavailable',
    ));
  }

  /// Current push state with the user-triggered enable action. A denied banner
  /// offers a retry (the OS shows the dialog again only after a permission
  /// reset) plus a hint to use system settings.
  Widget _pushCard(BuildContext context) {
    final perm = ref.watch(pushPermissionProvider);
    if (perm == PushPermission.granted) {
      return Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.sm),
        child: AppCard(
          key: const Key('np_push_enabled'),
          child: Row(
            children: [
              const Icon(
                Icons.notifications_active_outlined,
                color: AppColors.success,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(child: Text(context.tr('notifyprefs.push_enabled'))),
            ],
          ),
        ),
      );
    }
    final denied = perm == PushPermission.denied;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: AppCard(
        key: Key(denied ? 'np_push_denied' : 'np_push_enable'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  denied
                      ? Icons.notifications_off_outlined
                      : Icons.notifications_none,
                  color: denied ? AppColors.danger : AppColors.primary,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        context.tr(denied
                            ? 'notifyprefs.push_denied'
                            : 'notifyprefs.push_enable'),
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        context.tr(denied
                            ? 'notifyprefs.push_denied_hint'
                            : 'notifyprefs.push_enable_hint'),
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const Key('np_enable_push'),
                onPressed: _enablingPush ? null : _enablePush,
                icon: _enablingPush
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.notifications_active_outlined, size: 18),
                label: Text(context.tr(
                  denied
                      ? 'notifyprefs.push_retry'
                      : 'notifyprefs.push_enable',
                )),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _digestStatus(BuildContext context, NotifyPrefs d) {
    switch (digestEmailState(d)) {
      case DigestEmailState.none:
        return const SizedBox.shrink();
      case DigestEmailState.verified:
        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          child: Row(
            key: const Key('np_verified_badge'),
            children: [
              const Icon(Icons.verified_outlined, size: 18, color: AppColors.success),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  context.tr('notifyprefs.verified'),
                  style: const TextStyle(
                    color: AppColors.success,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        );
      case DigestEmailState.pending:
        final left = resendCooldownRemaining(_lastSent, DateTime.now());
        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.sm),
          child: Column(
            key: const Key('np_pending'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('notifyprefs.pending_title'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                context.tr('notifyprefs.pending_msg', {'email': d.digestEmailPending ?? ''}),
                style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('np_code'),
                      controller: _code,
                      keyboardType: TextInputType.number,
                      textDirection: TextDirection.ltr,
                      maxLength: 6,
                      inputFormatters: <TextInputFormatter>[
                        FilteringTextInputFormatter.digitsOnly,
                      ],
                      onChanged: (_) {
                        if (_codeErrorKey != null) setState(() => _codeErrorKey = null);
                      },
                      decoration: InputDecoration(
                        labelText: context.tr('notifyprefs.code'),
                        counterText: '',
                        errorText:
                            _codeErrorKey == null ? null : context.tr(_codeErrorKey!),
                        errorMaxLines: 3,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: OutlinedButton(
                      key: const Key('np_verify'),
                      style: OutlinedButton.styleFrom(minimumSize: const Size(72, 48)),
                      onPressed: _verifying ? null : _verify,
                      child: Text(context.tr('notifyprefs.verify')),
                    ),
                  ),
                ],
              ),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const Key('np_resend'),
                  onPressed: (_resending || left > 0) ? null : _resend,
                  child: Text(
                    left > 0
                        ? context.tr('notifyprefs.resend_in', {'s': '$left'})
                        : context.tr('notifyprefs.resend'),
                  ),
                ),
              ),
            ],
          ),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _draft;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('notifyprefs.title'))),
      body: _loading
          ? const SingleChildScrollView(child: LoadingList(itemCount: 4))
          : (d == null
              ? ErrorState(message: _loadError ?? '', onRetry: _load)
              : _form(context, d)),
    );
  }

  Widget _form(BuildContext context, NotifyPrefs d) {
    final tzItems = <String>[
      if (!kTimezones.contains(d.timezone)) d.timezone,
      ...kTimezones,
    ];
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        Text(
          context.tr('notifyprefs.channels'),
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          context.tr('notifyprefs.in_app_note'),
          style: const TextStyle(color: AppColors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: AppSpacing.sm),
        _pushCard(context),
        for (final type in kAlertTypes)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: AppCard(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.lg,
                      vertical: AppSpacing.xs,
                    ),
                    child: Text(
                      context.tr('notifyprefs.type.$type'),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  for (final ch in kChannels)
                    SwitchListTile(
                      key: Key('np_${type}_$ch'),
                      dense: true,
                      title: Text(
                        context.tr('notifyprefs.channel.$ch'),
                        overflow: TextOverflow.ellipsis,
                      ),
                      value: d.isOn(type, ch),
                      onChanged: (v) => _update(d.withChannel(type, ch, v)),
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.xs,
                ),
                child: Text(
                  context.tr('notifyprefs.quiet_title'),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Text(
                  context.tr('notifyprefs.quiet_hint'),
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              SwitchListTile(
                key: const Key('np_quiet_enable'),
                title: Text(
                  context.tr('notifyprefs.quiet_enable'),
                  overflow: TextOverflow.ellipsis,
                ),
                value: d.hasQuietHours,
                onChanged: (v) => _update(
                  v
                      ? d.copyWith(
                          quietStart: d.quietStart ?? '22:00',
                          quietEnd: d.quietEnd ?? '07:00',
                        )
                      : d.copyWith(clearQuiet: true),
                ),
              ),
              if (d.hasQuietHours) ...[
                ListTile(
                  key: const Key('np_quiet_start'),
                  leading: const Icon(Icons.bedtime_outlined),
                  title: Text(context.tr('notifyprefs.quiet_start')),
                  trailing: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(d.quietStart ?? ''),
                  ),
                  onTap: () => _pickTime(start: true),
                ),
                ListTile(
                  key: const Key('np_quiet_end'),
                  leading: const Icon(Icons.wb_sunny_outlined),
                  title: Text(context.tr('notifyprefs.quiet_end')),
                  trailing: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(d.quietEnd ?? ''),
                  ),
                  onTap: () => _pickTime(start: false),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                  child: Text(
                    context.tr('notifyprefs.quiet_summary', {
                      'start': d.quietStart ?? '',
                      'end': d.quietEnd ?? '',
                      'tz': d.timezone,
                    }),
                    key: const Key('np_quiet_summary'),
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.sm,
                  AppSpacing.lg,
                  AppSpacing.sm,
                ),
                child: InputDecorator(
                  decoration: InputDecoration(
                    labelText: context.tr('notifyprefs.timezone'),
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      key: const Key('np_timezone'),
                      isExpanded: true,
                      value: d.timezone,
                      items: [
                        for (final tz in tzItems)
                          DropdownMenuItem<String>(
                            value: tz,
                            child: Text(tz, overflow: TextOverflow.ellipsis),
                          ),
                      ],
                      onChanged: (v) {
                        if (v != null) _update(d.copyWith(timezone: v));
                      },
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppCard(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.tr('notifyprefs.language'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                children: [
                  ChoiceChip(
                    key: const Key('np_lang_ar'),
                    label: Text(context.tr('profile.language_ar')),
                    selected: d.language == 'ar',
                    onSelected: (_) => _update(d.copyWith(language: 'ar')),
                  ),
                  ChoiceChip(
                    key: const Key('np_lang_en'),
                    label: Text(context.tr('profile.language_en')),
                    selected: d.language == 'en',
                    onSelected: (_) => _update(d.copyWith(language: 'en')),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              TextField(
                key: const Key('np_email'),
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                onChanged: (_) {
                  if (_saved || _emailErrorKey != null) {
                    setState(() {
                      _saved = false;
                      _emailErrorKey = null;
                    });
                  }
                },
                decoration: InputDecoration(
                  labelText: context.tr('notifyprefs.email'),
                  helperText: context.tr('notifyprefs.email_hint'),
                  errorText: _emailErrorKey == null
                      ? null
                      : context.tr(_emailErrorKey!),
                ),
              ),
              _digestStatus(context, d),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        if (_saveErrorKey != null)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              context.tr(_saveErrorKey!) +
                  (_saveErrorText == null ? '' : ': $_saveErrorText'),
              key: const Key('np_save_error'),
              style: const TextStyle(color: AppColors.danger),
            ),
          ),
        if (_saved)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              context.tr('notifyprefs.saved'),
              key: const Key('np_saved'),
              style: const TextStyle(color: AppColors.success),
            ),
          ),
        PrimaryButton(
          label: context.tr('notifyprefs.save'),
          loading: _saving,
          onPressed: _saving ? null : _save,
        ),
        const SizedBox(height: AppSpacing.xl),
      ],
    );
  }
}
