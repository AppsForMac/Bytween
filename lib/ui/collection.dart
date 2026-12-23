import 'package:material_ui/material_ui.dart';

enum Collection {
  ember(
    'Ink & Ember',
    Color(0xff101010),
    Color(0xffffffff),
    Color(0xffff402e),
    Color(0xff101010),
  ),
  glacier(
    'Glacier Blue',
    Color(0xff0054b3),
    Color(0xff79c6ff),
    Color(0xff368df8),
    Color(0xff0c294d),
  ),
  cherry(
    'Cherry Cola',
    Color(0xff9c1537),
    Color(0xffff90a9),
    Color(0xffd52251),
    Color(0xff490f21),
  ),
  lavender(
    'Lavender',
    Color(0xff592db7),
    Color(0xffc4a4ff),
    Color(0xff8851fc),
    Color(0xff2d1558),
  ),
  aqua(
    'Tropical Aqua',
    Color(0xff006760),
    Color(0xff41e7ce),
    Color(0xff00bca9),
    Color(0xff003c3b),
  ),
  sand(
    'Desert Sand',
    Color(0xff854518),
    Color(0xfff6be83),
    Color(0xffc88746),
    Color(0xff402713),
  ),
  peach(
    'Peach Sorbet',
    Color(0xffa13617),
    Color(0xffffa387),
    Color(0xffff764f),
    Color(0xff501d12),
  ),
  olive(
    'Olive Luxe',
    Color(0xff496000),
    Color(0xffc1df59),
    Color(0xff94b719),
    Color(0xff2a3900),
  ),
  cyan(
    'Electric Cyan',
    Color(0xff006082),
    Color(0xff44dcff),
    Color(0xff00bbee),
    Color(0xff002e40),
  ),
  pistachio(
    'Pistachio',
    Color(0xff316520),
    Color(0xffa2df79),
    Color(0xff73b64b),
    Color(0xff193a14),
  );

  const Collection(this.title, this.light, this.dark, this.jewel, this.base);
  final String title;
  final Color light, dark, jewel, base;
  static const initial = Collection.ember;
  static Collection read(String? key) =>
      values.where((v) => v.name == key).firstOrNull ?? initial;
}

class CollectionPicker extends StatelessWidget {
  const CollectionPicker({
    super.key,
    required this.value,
    required this.onChanged,
  });
  final Collection value;
  final ValueChanged<Collection> onChanged;
  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: _Swatch(value),
    title: const Text('Color theme'),
    subtitle: Text(value.title),
    trailing: const Icon(Icons.chevron_right_rounded),
    onTap: () async {
      final chosen = await showDialog<Collection>(
        context: context,
        builder: (context) => SimpleDialog(
          title: const Text('Color theme'),
          children: [
            for (final c in Collection.values)
              ListTile(
                autofocus: c == value,
                selected: c == value,
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                leading: _Swatch(c),
                title: Text(c.title),
                trailing: c == value ? const Icon(Icons.check_rounded) : null,
                onTap: () => Navigator.pop(context, c),
              ),
          ],
        ),
      );
      if (context.mounted && chosen != null && chosen != value) {
        onChanged(chosen);
      }
    },
  );
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.c);
  final Collection c;
  @override
  Widget build(BuildContext context) => Container(
    width: 30,
    height: 30,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(color: Theme.of(context).dividerColor),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.lerp(c.dark, Colors.white, .55)!,
          c.jewel,
          c.light,
          c.base,
        ],
        stops: const [0, .48, .51, 1],
      ),
    ),
  );
}
