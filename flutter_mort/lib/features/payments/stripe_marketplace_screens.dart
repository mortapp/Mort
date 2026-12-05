import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_config.dart';
import '../../core/errors/mort_error.dart';
import '../../core/errors/user_facing_error.dart';
import '../../core/theme/mort_colors.dart';
import '../../core/theme/mort_spacing.dart';
import '../../core/utils/safe_uri.dart';
import '../../core/widgets/mort_widgets.dart';
import '../../data/models/stripe_payment_models.dart';
import '../../data/repositories/providers.dart';
import '../../data/repositories/stripe_marketplace_repository.dart';
import 'stripe_payment_sheet_service.dart';

class StripePayoutSetupScreen extends ConsumerStatefulWidget {
  const StripePayoutSetupScreen({super.key});

  @override
  ConsumerState<StripePayoutSetupScreen> createState() =>
      _StripePayoutSetupScreenState();
}

class _StripePayoutSetupScreenState
    extends ConsumerState<StripePayoutSetupScreen> {
  late Future<Map<String, dynamic>> _load;
  bool _busy = false;
  String? _selectedGuardianLinkId;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _load = Future.wait([
      ref.read(stripeMarketplaceRepositoryProvider).teenRecipientStatus(),
      ref
          .read(stripeMarketplaceRepositoryProvider)
          .guardianPaymentSetupOptions(),
    ]).then((values) => {'recipient': values[0], 'guardians': values[1]});
  }

  Future<bool> _confirmTeenPaymentSetup() async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Request guardian payout setup?'),
            content: const Text(
              'I am asking my linked guardian to set up a Stripe connected account in their own legal name so eligible MORT gig earnings can be transferred to that account. I understand this is separate from optional Guardian Mode, my guardian must review and explicitly accept the payment authorization, and my guardian—not me—will complete Stripe identity and bank verification. I can revoke this payment setup request in MORT.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Not now'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Send request'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _revokePaymentAuthorization(String authorizationId) async {
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Revoke payment authorization?'),
            content: const Text(
              'This blocks future transfers to the guardian-owned Stripe account. It does not reverse transfers already sent or close the guardian’s Stripe account.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Keep authorization'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Revoke'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || _busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(stripeMarketplaceRepositoryProvider)
          .revokeGuardianPaymentSetup(authorizationId);
      if (!mounted) return;
      setState(() {
        _notice =
            'Payment authorization revoked. Future transfers are blocked.';
        _reload();
      });
    } catch (error) {
      if (mounted) setState(() => _notice = userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _requestGuardianSetup(String guardianLinkId) async {
    if (_busy) return;
    final confirmed = await _confirmTeenPaymentSetup();
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await ref
          .read(stripeMarketplaceRepositoryProvider)
          .requestGuardianPaymentSetup(guardianLinkId);
      if (!mounted) return;
      setState(() {
        _notice =
            'Request sent. Your guardian must accept the separate payment authorization and complete Stripe onboarding. You cannot open or own the connected account yourself.';
        _reload();
      });
    } catch (error) {
      if (mounted) setState(() => _notice = userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MortScreen(
      children: [
        const MortHeader(
          eyebrow: 'Teen earnings',
          title: 'Guardian payout setup',
          subtitle:
              'Your guardian must own and complete the Stripe connected account. Your MORT teen profile and gig history remain yours.',
        ),
        const MortSafetyBanner(
          message:
              'This payment authorization is separate from optional Guardian Mode. It does not give a guardian unrestricted access to your MORT account, messages, or private activity.',
        ),
        FutureBuilder<Map<String, dynamic>>(
          future: _load,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const MortSkeletonCard();
            }
            if (snapshot.hasError) {
              return MortErrorState(
                title: 'Payout setup unavailable',
                message: userFacingError(snapshot.error),
              );
            }
            final recipient =
                snapshot.data?['recipient'] as Map<String, dynamic>? ?? {};
            final guardians =
                snapshot.data?['guardians'] as List<Map<String, dynamic>>? ??
                const [];
            final status = recipient['status']?.toString() ?? 'not_started';
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MortCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      MortBadge(
                        label: status.replaceAll('_', ' '),
                        color: recipient['recipient_ready'] == true
                            ? MortColors.accent
                            : MortColors.warning,
                      ),
                      const SizedBox(height: MortSpacing.sm),
                      Text(
                        recipient['recipient_ready'] == true
                            ? 'Your guardian-owned Stripe account is ready for server-side transfer eligibility checks.'
                            : status == 'guardian_consent_pending'
                            ? 'Your request is waiting for your guardian to accept.'
                            : 'No teen-owned Stripe account can be created. A guardian must complete the setup.',
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: MortSpacing.md),
                if (guardians.isNotEmpty) ...[
                  DropdownButtonFormField<String>(
                    value: _selectedGuardianLinkId,
                    decoration: const InputDecoration(
                      labelText: 'Choose your linked guardian',
                    ),
                    items: guardians.map((guardian) {
                      final id = guardian['guardian_link_id']?.toString() ?? '';
                      final name =
                          guardian['guardian_display_name']?.toString() ??
                          'Guardian';
                      return DropdownMenuItem(value: id, child: Text(name));
                    }).toList(),
                    onChanged: _busy
                        ? null
                        : (value) =>
                              setState(() => _selectedGuardianLinkId = value),
                  ),
                  const SizedBox(height: MortSpacing.sm),
                  MortButton(
                    label: 'Request payment setup',
                    icon: Icons.send_outlined,
                    busy: _busy,
                    onPressed: _selectedGuardianLinkId == null
                        ? null
                        : () => _requestGuardianSetup(_selectedGuardianLinkId!),
                  ),
                ] else
                  const MortCard(
                    child: Text(
                      'You do not have an active, mutually consented guardian link. Guardian Mode remains optional for MORT use, but Stripe payout setup requires a separate verified guardian authorization.',
                    ),
                  ),
                if (_notice != null) ...[
                  const SizedBox(height: MortSpacing.sm),
                  MortCard(color: MortColors.cardAlt, child: Text(_notice!)),
                ],
                const SizedBox(height: MortSpacing.sm),
                if (recipient['authorization_id'] is String &&
                    status != 'revoked')
                  MortButton(
                    label: 'Revoke payment authorization',
                    icon: Icons.block_outlined,
                    style: MortButtonStyle.secondary,
                    onPressed: _busy
                        ? null
                        : () => _revokePaymentAuthorization(
                            recipient['authorization_id'] as String,
                          ),
                  ),
                MortButton(
                  label: 'Refresh setup status',
                  icon: Icons.refresh,
                  style: MortButtonStyle.secondary,
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _notice = null;
                          _reload();
                        }),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class GuardianStripePaymentSetupScreen extends ConsumerStatefulWidget {
  const GuardianStripePaymentSetupScreen({super.key});

  @override
  ConsumerState<GuardianStripePaymentSetupScreen> createState() =>
      _GuardianStripePaymentSetupScreenState();
}

class _GuardianStripePaymentSetupScreenState
    extends ConsumerState<GuardianStripePaymentSetupScreen> {
  late Future<List<Map<String, dynamic>>> _load;
  bool _busy = false;
  String? _notice;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _load = ref
        .read(stripeMarketplaceRepositoryProvider)
        .pendingGuardianPaymentSetups();
  }

  Future<bool> _confirmPaymentAuthorization(String teenName) async {
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Authorize guardian-owned Stripe setup?'),
            content: Text(
              'I confirm I am $teenName’s legal guardian and at least 18 years old. I authorize MORT to associate the teen marketplace earnings with a Stripe Express connected account opened in my own legal name. I will provide accurate identity and payout details directly to Stripe and accept the applicable Stripe connected account agreement. I understand Stripe pays out to the bank account attached to my guardian-owned connected account; MORT records the teen marketplace earnings separately, and I am responsible for handling the teen funds in accordance with applicable law. MORT may use this account as the recipient destination for eligible transfers for the teen completed marketplace gigs. This authorization is separate from optional Guardian Mode and may be revoked in MORT, which blocks future transfers but does not reverse transfers already sent.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Not now'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Accept and continue'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _revokeSetup(Map<String, dynamic> row) async {
    final authorizationId = row['authorization_id']?.toString() ?? '';
    if (authorizationId.isEmpty || _busy) return;
    final confirmed =
        await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Revoke teen payment authorization?'),
            content: const Text(
              'This blocks future transfers to your connected account. It does not reverse transfers already sent or close your Stripe account.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Keep authorization'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Revoke'),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(stripeMarketplaceRepositoryProvider)
          .revokeGuardianPaymentSetup(authorizationId);
      if (!mounted) return;
      setState(() {
        _notice =
            'Payment authorization revoked. Future transfers are blocked.';
        _reload();
      });
    } catch (error) {
      if (mounted) setState(() => _notice = userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _continueSetup(Map<String, dynamic> row) async {
    if (_busy) return;
    final teenId = row['teen_user_id']?.toString() ?? '';
    final authorizationId = row['authorization_id']?.toString() ?? '';
    final consentVersion = row['consent_version']?.toString() ?? '';
    final teenName = row['teen_display_name']?.toString() ?? 'your teen';
    if (teenId.isEmpty || authorizationId.isEmpty || consentVersion.isEmpty) {
      setState(
        () => _notice = 'The payment authorization record is incomplete.',
      );
      return;
    }

    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final repository = ref.read(stripeMarketplaceRepositoryProvider);
      if (row['needs_consent'] == true) {
        final accepted = await _confirmPaymentAuthorization(teenName);
        if (!accepted) return;
        await repository.acceptGuardianPaymentSetup(
          authorizationId: authorizationId,
          consentVersion: consentVersion,
        );
      }

      await repository.createConnectedAccount(teenId: teenId);
      final origin = AppConfig.publicWebOrigin;
      final link = await repository.createOnboardingLink(
        teenId: teenId,
        returnUrl: '$origin/stripe/onboarding-return',
        refreshUrl: '$origin/stripe/onboarding-refresh',
      );
      final uri = safeStripeConnectUri(
        link['onboarding_url']?.toString() ?? '',
      );
      if (uri == null) throw StateError('Invalid Stripe onboarding URL.');
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened) throw StateError('Could not open Stripe onboarding.');
      if (!mounted) return;
      setState(() {
        _notice =
            'Stripe onboarding opened. Complete it in your own legal name, then return here to refresh status.';
        _reload();
      });
    } catch (error) {
      if (mounted) setState(() => _notice = userFacingError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MortScreen(
      children: [
        const MortHeader(
          eyebrow: 'Guardian payments',
          title: 'Teen payout authorizations',
          subtitle:
              'Only requests initiated by a linked teen appear here. You own the Stripe connected account and complete Stripe-hosted onboarding yourself.',
        ),
        const MortSafetyBanner(
          message:
              'This authorization is not Guardian Mode consent. Stripe identity documents, SSN details, and bank credentials are collected by Stripe, not MORT.',
        ),
        FutureBuilder<List<Map<String, dynamic>>>(
          future: _load,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const MortSkeletonCard();
            }
            if (snapshot.hasError) {
              return MortErrorState(
                title: 'Payment requests unavailable',
                message: userFacingError(snapshot.error),
              );
            }
            final rows = snapshot.data ?? const [];
            if (rows.isEmpty) {
              return const MortCard(
                child: Text(
                  'No guardian payment setup requests need your attention.',
                ),
              );
            }
            return Column(
              children: rows.map((row) {
                final name =
                    row['teen_display_name']?.toString() ?? 'MORT teen';
                final needsConsent = row['needs_consent'] == true;
                return Padding(
                  padding: const EdgeInsets.only(bottom: MortSpacing.sm),
                  child: MortCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        const SizedBox(height: MortSpacing.xs),
                        Text(
                          needsConsent
                              ? 'The teen requested a guardian-owned payout account. Your explicit payment authorization is required.'
                              : 'You authorized this setup. Complete or resume Stripe onboarding to finish account verification.',
                        ),
                        const SizedBox(height: MortSpacing.sm),
                        MortButton(
                          label: needsConsent
                              ? 'Review and authorize'
                              : 'Continue Stripe onboarding',
                          icon: Icons.open_in_new,
                          busy: _busy,
                          onPressed: _busy ? null : () => _continueSetup(row),
                        ),
                        const SizedBox(height: MortSpacing.xs),
                        MortButton(
                          label: 'Revoke payment authorization',
                          icon: Icons.block_outlined,
                          style: MortButtonStyle.secondary,
                          onPressed: _busy ? null : () => _revokeSetup(row),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            );
          },
        ),
        if (_notice != null) ...[
          const SizedBox(height: MortSpacing.sm),
          MortCard(color: MortColors.cardAlt, child: Text(_notice!)),
        ],
        MortButton(
          label: 'Refresh requests',
          icon: Icons.refresh,
          style: MortButtonStyle.secondary,
          onPressed: _busy
              ? null
              : () => setState(() {
                  _notice = null;
                  _reload();
                }),
        ),
      ],
    );
  }
}

class StripeJobFundingScreen extends ConsumerStatefulWidget {
  const StripeJobFundingScreen({super.key, required this.contractId});

  final String contractId;

  @override
  ConsumerState<StripeJobFundingScreen> createState() =>
      _StripeJobFundingScreenState();
}

class _StripeJobFundingScreenState
    extends ConsumerState<StripeJobFundingScreen> {
  late Future<Map<String, dynamic>> _load;
  bool _busy = false;
  bool _savePaymentMethod = false;
  String? _notice;
  MortFundingQuote? _pendingQuote;
  String? _paymentRequestId;
  String? _providerPaymentIntentId;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  void _reload() {
    _load = Future.wait([
      ref.read(stripeMarketplaceRepositoryProvider).runtimeStatus(),
      ref
          .read(stripeMarketplaceRepositoryProvider)
          .paymentSummary(widget.contractId),
    ]).then((values) => {'runtime': values[0], 'summary': values[1]});
  }

  Future<void> _requestQuote() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final repository = ref.read(stripeMarketplaceRepositoryProvider);
      if (_providerPaymentIntentId != null) {
        _notice =
            'A previous payment is awaiting status verification. Refresh payment status before requesting a new quote.';
        return;
      }
      final quote = await repository.createFundingQuote(
        contractId: widget.contractId,
      );
      if (quote.state != 'ACTIVE' ||
          quote.totalCents != quote.basePayCents + quote.serviceFeeCents) {
        throw MortCodedError(
          'funding_quote_invalid',
          'The server could not verify this funding quote. No payment was started.',
        );
      }
      _pendingQuote = quote;
      _paymentRequestId = null;
      _notice = quote.paymentEligibility
          ? 'Review the server-generated amount and fee below. No charge has been started.'
          : 'This quote is not payable until the recipient account is verified and approved. No charge has been started.';
      if (mounted) setState(() {});
    } catch (error) {
      if (!mounted) return;
      _notice = userFacingError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fund() async {
    if (_busy) return;
    final quote = _pendingQuote;
    if (quote == null) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      final repository = ref.read(stripeMarketplaceRepositoryProvider);
      if (_providerPaymentIntentId != null) {
        final prior = await repository.refreshPaymentStatus(
          _providerPaymentIntentId!,
        );
        final priorState = prior['state']
            ?.toString()
            .replaceAll('_', '')
            .toUpperCase();
        if (priorState == 'SUCCEEDED') {
          _pendingQuote = null;
          _paymentRequestId = null;
          _providerPaymentIntentId = null;
          _notice = 'Payment confirmed by MORT. This job is funded.';
          if (mounted) setState(_reload);
          return;
        }
        if (priorState == 'CANCELED' ||
            priorState == 'CANCELLED' ||
            priorState == 'FAILED') {
          _pendingQuote = null;
          _paymentRequestId = null;
          _providerPaymentIntentId = null;
          _notice =
              'The prior payment attempt ended without a confirmed charge. Request a fresh quote before trying again.';
          return;
        }
        if (priorState != 'REQUIRESPAYMENTMETHOD' && priorState != 'DECLINED') {
          _notice =
              'MORT is still verifying this payment. Refresh its status before attempting another payment.';
          return;
        }
      }
      if (!quote.expiresAt.isAfter(DateTime.now().toUtc())) {
        _pendingQuote = null;
        _paymentRequestId = null;
        _providerPaymentIntentId = null;
        _notice =
            'This quote expired. Request a new quote and review its amount before paying.';
        return;
      }
      if (quote.state != 'ACTIVE' ||
          quote.totalCents != quote.basePayCents + quote.serviceFeeCents) {
        throw MortCodedError(
          'funding_quote_invalid',
          'The server could not verify this funding quote. No payment was started.',
        );
      }
      if (!quote.paymentEligibility) {
        _notice =
            'Payment is blocked until the recipient account is verified and approved. No charge was started.';
        return;
      }
      if (_savePaymentMethod) {
        await repository.recordSavedPaymentConsent(widget.contractId);
      }
      _paymentRequestId ??= const Uuid().v4();
      final initialization = await repository.createPaymentSheet(
        quoteId: quote.quoteId,
        requestId: _paymentRequestId!,
        savePaymentMethod: _savePaymentMethod,
        savedPaymentConsentVersion: _savePaymentMethod
            ? StripeMarketplaceRepository.savedPaymentConsentVersion
            : null,
      );
      final paymentIntentId =
          initialization['provider_payment_intent_id'] ??
          initialization['payment_intent_id'];
      if (paymentIntentId is! String || !paymentIntentId.startsWith('pi_')) {
        throw MortCodedError(
          'payment_intent_reference_invalid',
          'The payment service did not return a verifiable payment reference. No payment was confirmed.',
        );
      }
      _providerPaymentIntentId = paymentIntentId;

      final completed = await const StripePaymentSheetService().present(
        initialization,
      );
      final state = await repository.refreshPaymentStatus(paymentIntentId);
      if (!mounted) return;
      final normalizedState = state['state']
          ?.toString()
          .replaceAll('_', '')
          .toUpperCase();
      if (normalizedState == 'SUCCEEDED') {
        _pendingQuote = null;
        _paymentRequestId = null;
        _providerPaymentIntentId = null;
        _notice = 'Payment confirmed by MORT. This job is funded.';
        _reload();
      } else if (!completed && normalizedState == 'REQUIRESPAYMENTMETHOD') {
        _notice =
            'Payment Sheet was canceled. No funded status was recorded; you can retry this same payment safely.';
      } else {
        _notice =
            'MORT is waiting for verified provider confirmation before showing this job as funded.';
      }
    } catch (error) {
      if (!mounted) return;
      _notice = userFacingError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return MortScreen(
      children: [
        const MortHeader(
          eyebrow: 'Real-world job payment',
          title: 'Review job funding',
          subtitle:
              'Stripe processes the charge. The accepted MORT contract controls the amount; the phone cannot change it.',
        ),
        FutureBuilder<Map<String, dynamic>>(
          future: _load,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const MortSkeletonCard();
            }
            if (snapshot.hasError) {
              return MortErrorState(
                title: 'Funding preview unavailable',
                message: userFacingError(snapshot.error),
              );
            }
            final runtime = snapshot.data?['runtime'] as Map<String, dynamic>;
            final summary = snapshot.data?['summary'] as Map<String, dynamic>;
            final quote = _pendingQuote;
            final fundingEnabled =
                runtime['payments_enabled'] == true &&
                runtime['job_funding_enabled'] == true;
            final nativeSupported =
                AppConfig.supportsStripePaymentSheet && !kIsWeb;
            final alreadyFunded = summary['funding_status'] == 'funded';
            final canContinue =
                fundingEnabled &&
                nativeSupported &&
                !alreadyFunded &&
                !_busy &&
                (quote == null || quote.paymentEligibility);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                MortCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (quote == null)
                        const Text(
                          'Request a server-generated quote to review the exact agreed gig amount and fixed service fee. No charge begins while you review it.',
                        ),
                      if (quote != null) ...[
                        _MoneyRow(
                          label: 'Agreed gig amount',
                          cents: quote.basePayCents,
                          currency: quote.currencyCode,
                        ),
                        _MoneyRow(
                          label: 'MORT fixed service fee',
                          cents: quote.serviceFeeCents,
                          currency: quote.currencyCode,
                        ),
                        const Divider(),
                        _MoneyRow(
                          label: 'Total adult charge',
                          cents: quote.totalCents,
                          currency: quote.currencyCode,
                          emphasize: true,
                        ),
                        Text(
                          'Quote expires ${DateFormat.yMMMd().add_jm().format(quote.expiresAt.toLocal())}.',
                        ),
                      ],
                      const SizedBox(height: MortSpacing.sm),
                      MortBadge(
                        label:
                            'Funding: ${_label(summary['funding_status'] ?? 'unfunded')}',
                        color: summary['funding_status'] == 'funded'
                            ? MortColors.accent
                            : MortColors.warning,
                      ),
                    ],
                  ),
                ),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: _savePaymentMethod,
                  onChanged:
                      fundingEnabled &&
                          nativeSupported &&
                          !_busy &&
                          quote == null &&
                          !alreadyFunded
                      ? (value) => setState(() => _savePaymentMethod = value)
                      : null,
                  title: const Text('Save payment method'),
                  subtitle: const Text(
                    'Save this payment method for faster funding of future MORT jobs that you choose to confirm. It will not authorize a new charge based only on a review decision.',
                  ),
                ),
                MortButton(
                  label: quote == null
                      ? 'Get server-generated quote'
                      : 'Confirm amount and continue to Stripe',
                  icon: Icons.lock_outline,
                  onPressed: canContinue
                      ? quote == null
                            ? _requestQuote
                            : _fund
                      : null,
                ),
                if (alreadyFunded)
                  const Padding(
                    padding: EdgeInsets.only(top: MortSpacing.sm),
                    child: Text(
                      'MORT already reports this agreement as funded. No additional charge can be started here.',
                    ),
                  ),
                if (!nativeSupported)
                  const Padding(
                    padding: EdgeInsets.only(top: MortSpacing.sm),
                    child: Text(
                      'This build does not include Stripe Payment Sheet. No job funding can start from this app.',
                    ),
                  ),
                if (!fundingEnabled)
                  const Padding(
                    padding: EdgeInsets.only(top: MortSpacing.sm),
                    child: Text(
                      'Stripe job funding is off at the server. No live or sandbox charge can start.',
                    ),
                  ),
                if (quote != null && !quote.paymentEligibility)
                  const Padding(
                    padding: EdgeInsets.only(top: MortSpacing.sm),
                    child: Text(
                      'Funding is blocked until the approved recipient account is ready. No payment can be started from this quote.',
                    ),
                  ),
                if (_notice != null) ...[
                  const SizedBox(height: MortSpacing.sm),
                  MortCard(color: MortColors.cardAlt, child: Text(_notice!)),
                ],
                const SizedBox(height: MortSpacing.sm),
                const MortSafetyBanner(
                  message:
                      'MORT is not a bank or licensed escrow provider. Transfers, refunds, disputes, and payout timing depend on Stripe, the accepted agreement, and authorized review.',
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _MoneyRow extends StatelessWidget {
  const _MoneyRow({
    required this.label,
    required this.cents,
    required this.currency,
    this.emphasize = false,
  });

  final String label;
  final Object? cents;
  final Object? currency;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final amount = cents is num ? (cents as num).toDouble() / 100 : 0.0;
    final code = currency?.toString() ?? 'USD';
    final value = NumberFormat.simpleCurrency(name: code).format(amount);
    final style = emphasize
        ? Theme.of(context).textTheme.titleMedium
        : Theme.of(context).textTheme.bodyLarge;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          Text(value, style: style),
        ],
      ),
    );
  }
}

String _label(Object? value) => value
    .toString()
    .replaceAll('_', ' ')
    .split(' ')
    .where((part) => part.isNotEmpty)
    .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
    .join(' ');
