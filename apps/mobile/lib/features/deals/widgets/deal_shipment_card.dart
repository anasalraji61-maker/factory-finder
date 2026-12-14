import 'package:factory_finder/core/i18n/error_messages.dart';
import 'package:factory_finder/core/i18n/tr.dart';
import 'package:factory_finder/core/theme/app_theme.dart';
import 'package:factory_finder/core/widgets/widgets.dart';
import 'package:factory_finder/features/deals/deals_repository.dart';
import 'package:factory_finder/features/tracking/data/tracking_models.dart';
import 'package:factory_finder/features/tracking/data/tracking_repository.dart';
import 'package:factory_finder/features/tracking/screens/tracking_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

/// Compact status card of the shipment linked to a deal (`deal_id`): normalized
/// status, newest event, ETA and an inline refresh. Tapping opens the full
/// tracking screen. Renders nothing while there is no linked shipment.
class DealShipmentCard extends ConsumerStatefulWidget {
  const DealShipmentCard({super.key, required this.dealId});

  final String dealId;

  @override
  ConsumerState<DealShipmentCard> createState() => _DealShipmentCardState();
}

class _DealShipmentCardState extends ConsumerState<DealShipmentCard> {
  bool _refreshing = false;

  Future<void> _refresh(Shipment shipment) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    String message;
    try {
      await ref.read(trackingRepositoryProvider).refresh(shipment.id);
      // The card watches the deal-scoped lookup; the tracking screens watch the
      // id/list providers. Refresh all of them so every view converges.
      ref.invalidate(dealShipmentProvider(widget.dealId));
      ref.invalidate(shipmentProvider(shipment.id));
      ref.invalidate(shipmentsProvider);
      message = context.tr('tracking.refreshed');
    } catch (e) {
      if (!mounted) return;
      message = '${context.tr('tracking.refresh_failed')}\n${localizedError(context, e)}';
    }
    if (!mounted) return;
    setState(() => _refreshing = false);
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final shipment = ref.watch(dealShipmentProvider(widget.dealId)).valueOrNull;
    if (shipment == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final latest = shipment.events.isEmpty ? null : shipment.events.first;
    return AppCard(
      key: const Key('deal_shipment_card'),
      onTap: () => context.push('/logistics/tracking/${shipment.id}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.tr('deals.detail.shipment'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w800),
                ),
              ),
              if (_refreshing)
                const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                IconButton(
                  key: const Key('deal_shipment_refresh'),
                  tooltip: context.tr('tracking.refresh'),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  icon: const Icon(Icons.refresh, size: 20),
                  onPressed: () => _refresh(shipment),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              StatusChip(status: shipment.status),
              if (shipment.delayed)
                Text(
                  context.tr('tracking.delayed'),
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: AppColors.warning),
                ),
            ],
          ),
          if (latest != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              latest.description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            if (latest.hasTime)
              Text(
                dealShipmentEventLabel(latest),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: AppColors.textSecondary),
              ),
          ],
          if (shipment.eta != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              context.tr('deals.detail.shipment_eta', {
                'd': dateLabel(shipment.eta!),
              }),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: AppColors.textSecondary),
            ),
          ],
        ],
      ),
    );
  }
}

/// `location · date time` of an event, or just the date/time when it has no place.
String dealShipmentEventLabel(TrackingEvent event) => [
      if (event.location.isNotEmpty) event.location,
      dateTimeLabel(event.time),
    ].join(' · ');
