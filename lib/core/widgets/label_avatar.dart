import 'package:flutter/material.dart';

/// 标签头像：柔和底色 + emoji。
///
/// 之前标签在「标签管理」和「标签统计」里都被画成一个纯色圆角方块，
/// 十个标签排在一起就是一列色块，既分不清是什么，也不好看。
/// 标签表里本来就存了 emoji 字段（📚 学习 / 💻 工作 / 🎓 网课 …），
/// 时间轴和复盘页也一直在用，只有这两处漏掉了。
///
/// 底色用标签色 12% 透明度，而不是直接用标签色：emoji 本身已经是彩色的，
/// 再压一块高饱和底会糊成一团。
class LabelAvatar extends StatelessWidget {
  const LabelAvatar({
    super.key,
    required this.color,
    required this.emoji,
    this.size = 40,
  });

  final Color color;
  final String emoji;
  final double size;

  @override
  Widget build(BuildContext context) {
    final glyph = emoji.trim();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: glyph.isEmpty
          ? Icon(
              Icons.label_outline,
              size: size * 0.5,
              color: color,
            )
          : Text(
              glyph,
              // emoji 的视觉重心偏低，行高放开一点才不会贴底
              style: TextStyle(fontSize: size * 0.48, height: 1.1),
            ),
    );
  }
}
