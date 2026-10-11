package com.wsparciemaszynisty.maszynista_metra

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var sensorRecorder: SensorRecorderChannels? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        sensorRecorder = SensorRecorderChannels(
            applicationContext,
            flutterEngine.dartExecutor.binaryMessenger,
        )
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        sensorRecorder?.dispose()
        sensorRecorder = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
