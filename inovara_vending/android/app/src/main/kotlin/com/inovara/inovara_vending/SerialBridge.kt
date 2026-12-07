package com.inovara.inovara_vending

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.StandardMethodCodec
import java.io.FileInputStream
import java.io.FileOutputStream
import java.lang.reflect.Field
import java.lang.reflect.Method
import java.nio.ByteBuffer

class SerialBridge {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val codec = StandardMethodCodec.INSTANCE
    private var opened: OpenSerial? = null
    private var reader: Thread? = null
    @Volatile private var running = false
    @Volatile private var eventsActive = false
    private var eventSender: ((ByteArray) -> Unit)? = null
    private val rxLock = Any()
    private val rxBuffer = ArrayList<Byte>()

    fun attach(engine: FlutterEngine): String? {
        return try {
            val dartMessenger = dartMessenger(engine)
            val setHandler = method(dartMessenger, "setMessageHandler", 2)
            val send = method(dartMessenger, "send", 2)
            eventSender = { chunk ->
                send.invoke(dartMessenger, EVENTS, ok(chunk))
            }
            setHandler.invoke(dartMessenger, METHOD, methodHandler())
            setHandler.invoke(dartMessenger, EVENTS, eventHandler())
            null
        } catch (error: Throwable) {
            error.toString()
        }
    }

    private fun methodHandler(): BinaryMessenger.BinaryMessageHandler {
        return BinaryMessenger.BinaryMessageHandler { message, reply ->
            if (message == null) {
                reply.reply(null)
                return@BinaryMessageHandler
            }
            val call = try {
                codec.decodeMethodCall(message)
            } catch (error: Throwable) {
                reply.reply(fail("bad-call", error.message, null))
                return@BinaryMessageHandler
            }
            when (val encoded = handle(call)) {
                null -> reply.reply(null)
                else -> reply.reply(encoded)
            }
        }
    }

    private fun handle(call: MethodCall): ByteBuffer? {
        return try {
            when (call.method) {
                "listPorts" -> ok(SerialPort.listPorts())
                "open" -> {
                    val path = call.argument<String>("path") ?: "/dev/ttyS1"
                    val baud = call.argument<Int>("baud") ?: 115200
                    ok(openPort(path, baud))
                }
                "write" -> {
                    val data = call.argument<ByteArray>("data")
                    if (data == null) {
                        fail("bad-args", "Missing data", null)
                    } else {
                        ok(writePort(data))
                    }
                }
                "close" -> {
                    closePort()
                    ok(true)
                }
                "drain" -> ok(drainBytes())
                "clearRx" -> {
                    clearRx()
                    ok(true)
                }
                else -> null
            }
        } catch (error: Throwable) {
            fail("serial", error.toString(), null)
        }
    }

    private fun eventHandler(): BinaryMessenger.BinaryMessageHandler {
        return BinaryMessenger.BinaryMessageHandler { message, reply ->
            if (message == null) {
                reply.reply(null)
                return@BinaryMessageHandler
            }
            val call = try {
                codec.decodeMethodCall(message)
            } catch (error: Throwable) {
                reply.reply(fail("bad-call", error.message, null))
                return@BinaryMessageHandler
            }
            when (call.method) {
                "listen" -> {
                    eventsActive = true
                    reply.reply(ok(null))
                }
                "cancel" -> {
                    eventsActive = false
                    reply.reply(ok(null))
                }
                else -> reply.reply(null)
            }
        }
    }

    private fun openPort(path: String, baud: Int): String? {
        closePort()
        var descriptor = SerialPort.openPort(path, baud)
        if (descriptor == null) {
            SerialPort.allowRootAccess(path)
            descriptor = SerialPort.openPort(path, baud)
        }
        val openedDescriptor = descriptor ?: return SerialPort.readError().ifEmpty { "Cannot open $path" }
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
            // Drop any stale RX so the next drain only sees the reply to this write.
            clearRx()
            port.output.write(data)
            port.output.flush()
            null
        } catch (error: Exception) {
            error.message ?: "Write failed"
        }
    }

    private fun clearRx() {
        opened?.let { SerialPort.flush(it.fd) }
        synchronized(rxLock) {
            rxBuffer.clear()
        }
    }

    private fun readLoop(input: FileInputStream) {
        val buffer = ByteArray(256)
        while (running) {
            try {
                val count = input.read(buffer)
                if (count > 0) {
                    val chunk = buffer.copyOf(count)
                    synchronized(rxLock) {
                        for (byte in chunk) {
                            rxBuffer.add(byte)
                        }
                    }
                    // Keep a copy for EventChannel listeners, but Dart also drains
                    // after each write so Android 5 still gets replies.
                    if (eventsActive) {
                        val copy = chunk.copyOf()
                        mainHandler.post { eventSender?.invoke(copy) }
                    }
                } else if (count < 0) {
                    break
                }
            } catch (_: Exception) {
                break
            }
        }
    }

    private fun drainBytes(): ByteArray {
        synchronized(rxLock) {
            if (rxBuffer.isEmpty()) {
                return ByteArray(0)
            }
            val out = ByteArray(rxBuffer.size)
            for (index in rxBuffer.indices) {
                out[index] = rxBuffer[index]
            }
            rxBuffer.clear()
            return out
        }
    }

    private fun closePort() {
        running = false
        opened?.close()
        opened = null
        reader = null
        synchronized(rxLock) {
            rxBuffer.clear()
        }
    }

    private fun ok(value: Any?): ByteBuffer = codec.encodeSuccessEnvelope(value)!!

    private fun fail(code: String, message: String?, details: Any?): ByteBuffer {
        return codec.encodeErrorEnvelope(code, message, details)!!
    }

    companion object {
        const val METHOD = "com.inovara.vending/serial"
        const val EVENTS = "com.inovara.vending/serial-events"
        private val descriptorField: Field =
            java.io.FileDescriptor::class.java.getDeclaredField("descriptor").apply {
                isAccessible = true
            }

        private fun dartMessenger(engine: FlutterEngine): Any {
            val field = engine.dartExecutor.javaClass.getDeclaredField("dartMessenger")
            field.isAccessible = true
            return field.get(engine.dartExecutor)
        }

        private fun method(target: Any, name: String, arity: Int): Method {
            return target.javaClass.methods.first { candidate ->
                candidate.name == name && candidate.parameterTypes.size == arity
            }
        }
    }
}
