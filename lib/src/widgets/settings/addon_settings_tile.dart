import 'package:flutter/material.dart';

import '../../platform/device_capabilities.dart';
import '../../theme/reelish_icons.dart';
import 'settings_components.dart';

/// One installed add-on in Settings: a switch and a remove button. Used by
/// the Stremio add-ons and subtitle addons pages, on every interface.
class AddonSettingsTile extends StatelessWidget {
  const AddonSettingsTile({
    super.key,
    required this.icon,
    required this.name,
    required this.description,
    required this.enabled,
    required this.onToggle,
    required this.onRemove,
  });

  final IconData icon;
  final String name;
  final String description;
  final bool enabled;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final tv = DeviceCapabilities.isTv;
    final toggle = Semantics(
      label: 'Search $name',
      child: Switch.adaptive(value: enabled, onChanged: onToggle),
    );
    final remove = IconButton(
      tooltip: 'Remove $name',
      onPressed: onRemove,
      icon: const Icon(ReelishIcons.trash),
    );
    final tile = SettingsTile(
      icon: icon,
      title: name,
      description: description,
      mergeSemantics: tv,
      onTap: tv ? () => onToggle(!enabled) : null,
      trailing: tv
          ? ExcludeFocus(child: toggle)
          : Row(mainAxisSize: MainAxisSize.min, children: [toggle, remove]),
    );
    if (!tv) return tile;
    // A remote moving down passes controls at the far right, so the row
    // itself is the stop: Select switches it, and Remove is to its right.
    return Row(
      children: [
        Expanded(child: tile),
        remove,
        const SizedBox(width: 12),
      ],
    );
  }
}
