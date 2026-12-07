#include <jni.h>
#include <stdio.h>
#include <fcntl.h>
#include <unistd.h>
#include <termios.h>
#include <errno.h>
#include <string.h>

static char last_error[160];

static void set_error(const char *prefix) {
    snprintf(last_error, sizeof(last_error), "%s: %s", prefix, strerror(errno));
}

static speed_t to_speed(int baudrate) {
    switch (baudrate) {
        case 9600: return B9600;
        case 19200: return B19200;
        case 38400: return B38400;
        case 57600: return B57600;
        case 115200: return B115200;
        default: return B115200;
    }
}

JNIEXPORT jstring JNICALL
Java_com_inovara_inovara_1vending_SerialPort_lastError(JNIEnv *env, jclass clazz) {
    return (*env)->NewStringUTF(env, last_error);
}

JNIEXPORT jobject JNICALL
Java_com_inovara_inovara_1vending_SerialPort_open(JNIEnv *env, jclass clazz, jstring path, jint baudrate) {
    const char *cpath = (*env)->GetStringUTFChars(env, path, NULL);
    int fd = open(cpath, O_RDWR | O_NOCTTY);
    if (fd < 0) {
        set_error(cpath);
        (*env)->ReleaseStringUTFChars(env, path, cpath);
        return NULL;
    }
    (*env)->ReleaseStringUTFChars(env, path, cpath);

    struct termios cfg;
    if (tcgetattr(fd, &cfg) != 0) {
        set_error("tcgetattr");
        close(fd);
        return NULL;
    }
    cfmakeraw(&cfg);
    speed_t speed = to_speed(baudrate);
    cfsetispeed(&cfg, speed);
    cfsetospeed(&cfg, speed);
    cfg.c_cflag |= (CLOCAL | CREAD);
    cfg.c_cflag &= ~CSIZE;
    cfg.c_cflag |= CS8;
    cfg.c_cflag &= ~(PARENB | CSTOPB | CRTSCTS);
    cfg.c_cc[VMIN] = 0;
    cfg.c_cc[VTIME] = 2;
    if (tcsetattr(fd, TCSANOW, &cfg) != 0) {
        set_error("tcsetattr");
        close(fd);
        return NULL;
    }
    tcflush(fd, TCIOFLUSH);

    jclass fd_class = (*env)->FindClass(env, "java/io/FileDescriptor");
    jmethodID ctor = (*env)->GetMethodID(env, fd_class, "<init>", "()V");
    jobject file_descriptor = (*env)->NewObject(env, fd_class, ctor);
    jfieldID field = (*env)->GetFieldID(env, fd_class, "descriptor", "I");
    (*env)->SetIntField(env, file_descriptor, field, fd);
    last_error[0] = '\0';
    return file_descriptor;
}

JNIEXPORT void JNICALL
Java_com_inovara_inovara_1vending_SerialPort_closeNative(JNIEnv *env, jclass clazz, jint fd) {
    if (fd >= 0) {
        close(fd);
    }
}
