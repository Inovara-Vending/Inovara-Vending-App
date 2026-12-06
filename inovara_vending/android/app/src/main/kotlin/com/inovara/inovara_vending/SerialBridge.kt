package com.inovara.inovara_vending

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.FileInputStream
import java.io.FileOutputStream
import java.lang.reflect.Field

class SerialBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var opened: OpenSerial? = null
    private var reader: Thread? = null
    @Volatile private var running = false
    private var events: EventChannel.EventSink? = null

    fun attach(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, METHOD)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listPorts" -> result.success(SerialPort.listPorts())
                    "open" -> {
                        val path = call.argument<String>("path") ?: "/dev/ttyS1"
                        val baud = call.argument<Int>("baud") ?: 115200
                        result.success(openPort(path, baud))
                    }
                    "write" -> {
                        val data = call.argument<ByteArray>("data")
                        if (data == null) {
                            result.error("bad-args", "Missing data", null)
                        } else {
                            result.success(writePort(data))
                        }
                    }
                    "close" -> {
                        closePort()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
        EventChannel(engine.dartExecutor.binaryMessenger, EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, sink: EventChannel.EventSink) {
                    events = sink
                }

                override fun onCancel(arguments: Any?) {
                    events = null
                }
            })
    }

    private fun openPort(path: String, baud: Int): String? {
        closePort()
        var descriptor = SerialPort.open(path, baud)
        if (descriptor == null) {
            SerialPort.allowRootAccess(path)
            descriptor = SerialPort.open(path, baud)
        }
        val openedDescriptor = descriptor ?: return SerialPort.lastError().ifEmpty { "Cannot open $path" }
        val fd = descriptorField.getInt(openedDescriptor)
        val input = FileInputStream(openedDescriptor)
        val output = FileOutputStream(openedDescriptor)
        opened = OpenSerial(input, output, fd)
        running = true
        reader = Thread({ readLoop(input) }, "orange-serial").also { it.start() }
        return null
    }

    private fun writePort(data: ByteArray): String? {
        val port = opened ?: return "Serial port is not open"
        return try {
            port.output.write(data)
            port.output.flush()
            null
        } catch (error: Exception) {
            error.message ?: "Write failed"
        }
    }

    private fun readLoop(input: FileInputStream) {
        val buffer = ByteArray(256)
        while (running) {
            try {
                val count = input.read(buffer)
                if (count > 0) {
                    val chunk = buffer.copyOf(count)
                    mainHandler.post { events?.success(chunk) }
                } else if (count < 0) {
                    break
                }
            } catch (_: Exception) {
                if (running) {
                    mainHandler.post { events?.error("read", "Serial read failed", null) }
                }
                break
            }
        }
    }

    private fun closePort() {
        running = false
        opened?.close()
        opened = null
        reader = null
    }

    companion object {
        const val METHOD = "com.inovara.vending/serial"
        const val EVENTS = "com.inovara.vending/serial-events"
        private val descriptorField: Field =
            java.io.FileDescriptor::class.java.getDeclaredField("descriptor")
    }
}
