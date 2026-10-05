import 'package:flutter/material.dart';
import 'package:loading_animation_widget/loading_animation_widget.dart';

import '../../AppColors.dart';
class LoadingScreen extends StatelessWidget {
  final double loadingProgress;

  const LoadingScreen({Key? key, required this.loadingProgress}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.cardBg,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            LoadingAnimationWidget.staggeredDotsWave(
              color: const Color(0xFF0B6B57),
              size: 100,
            ),
            const SizedBox(height: 30),
            LinearProgressIndicator(
              value: loadingProgress,
              borderRadius: BorderRadius.circular(999),
              backgroundColor: AppColors.tealDarkLt,
              valueColor: const AlwaysStoppedAnimation<Color>(Color(0xFF0B6B57)),
              minHeight: 8,
            ),
            const SizedBox(height: 20),
            Text(
              'Loading... ${(loadingProgress ).toStringAsFixed(0)}%',
              style: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0B6B57),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
