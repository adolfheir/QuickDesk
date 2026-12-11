// Copyright 2026 QuickDesk Authors
// QuickDesk Qt Application Entry Point

#include <QApplication>
#include <QByteArray>
#include <QFontDatabase>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QProcess>
#include <QSharedMemory>
#include <QJSEngine>
#include <QtQuickControls2/QQuickStyle>

#include <cstdio>

#include "core/localconfigcenter.h"
#include "core/userdatacenter.h"
#include "infra/env/applicationcontext.h"
#include "infra/log/log.h"

#include "api/OcrEngine.h"
#include "controller/MainController.h"
#include "manager/ServerManager.h"
#include "manager/HostManager.h"
#include "manager/ClientManager.h"
#include "manager/SharedMemoryManager.h"
#include "component/VideoFrameProvider.h"
#include "component/KeycodeMapper.h"
#include "component/CursorImageProvider.h"
#include "component/SystemTrayManager.h"
#include "component/ScreenGeometryProvider.h"
#include "viewmodel/configviewmodel.h"
#include "viewmodel/connectionlistmodel.h"
#include "language/languagemanage.h"
#include "common/ProcessStatus.h"
#include "common/SshProxy.h"

namespace {

int runSshProxy(int argc, char* argv[])
{
    QCoreApplication app(argc, argv);
    const QString deviceId = argc == 3 ? QString::fromLocal8Bit(argv[2]) : QString();
    if (!quickdesk::isSshDeviceId(deviceId)) {
        std::fputs("Usage: QuickDesk --ssh-proxy <nine-digit device ID>\n", stderr);
        return 1;
    }

    const QString helperPath = quickdesk::findSshProxyHelper();
    if (helperPath.isEmpty()) {
        std::fputs("QuickDesk SSH helper is unavailable.\n", stderr);
        return 1;
    }

    auto& config = core::LocalConfigCenter::instance();
    // Match the GUI's data path before setting an organization name.
    if (!infra::ApplicationContext::instance().init() || !config.init()) {
        std::fputs("Unable to load QuickDesk settings.\n", stderr);
        return 1;
    }
    const QString serverUrl = config.signalingServerUrl();
    const QString apiKey = config.apiKey();
    if (serverUrl.isEmpty() || apiKey.isEmpty()) {
        std::fputs("Configure a private signaling server in QuickDesk first.\n", stderr);
        return 1;
    }

    auto environment = QProcessEnvironment::systemEnvironment();
    environment.insert(QStringLiteral("QD_SSH_API_KEY"), apiKey);
    environment.remove(QStringLiteral("QD_SSH_DEVICE_SECRET"));

    QProcess proxy;
    proxy.setProcessEnvironment(environment);
    proxy.setInputChannelMode(QProcess::ForwardedInputChannel);
    proxy.setProcessChannelMode(QProcess::ForwardedChannels);
    proxy.start(helperPath, {QStringLiteral("proxy"), QStringLiteral("--server"), serverUrl,
                             QStringLiteral("--device-id"), deviceId});
    if (!proxy.waitForStarted()) {
        std::fputs("Unable to start the QuickDesk SSH helper.\n", stderr);
        return 1;
    }
    if (!proxy.waitForFinished(-1) || proxy.exitStatus() != QProcess::NormalExit) {
        return 1;
    }
    return proxy.exitCode();
}

} // namespace

int main(int argc, char *argv[])
{
    if (argc > 1 && QByteArray(argv[1]) == "--ssh-proxy") {
        return runSshProxy(argc, argv);
    }

    QSharedMemory sharedMemory("quick_coder_qdsm");
    // attach成功说明已经create过了，直接退出
    if (sharedMemory.attach()) {
        return 0;
    }
    sharedMemory.create(1);

    QApplication::setHighDpiScaleFactorRoundingPolicy(
        Qt::HighDpiScaleFactorRoundingPolicy::PassThrough);

    QApplication app(argc, argv);
    
    // 设置应用图标
    app.setWindowIcon(QIcon(":/QuickDesk.ico"));

    // infra
    infra::ApplicationContext::instance().init();
    infra::Log::instance().init(infra::ApplicationContext::instance().logPath());
    LOG_INFO("start app {}, log level:{} ********", infra::ApplicationContext::instance().applicationName().toStdString(), SPDLOG_ACTIVE_LEVEL);
    infra::ApplicationContext::instance().setApplicationVersion(APP_VERSION_STR);
    LOG_INFO("current version:{}", infra::ApplicationContext::instance().applicationVersion().toStdString());

    // QML FileDialog需要这个
    // 放在ApplicationContext::init后面设置，否则OrganizationName会包含在QStandardPaths::AppLocalDataLocation目录中
    app.setOrganizationName("QuickCoder");
    app.setApplicationName("QuickDesk");

    // 设置 Qt Quick Controls 使用 Basic 样式（允许完全自定义）
    QQuickStyle::setStyle("Basic");
    
    LOG_INFO("QuickDesk starting...");
    LOG_INFO("Qt version: {}", qVersion());

    core::LocalConfigCenter::instance().init();
    core::UserDataCenter::instance().init();
    LanguageManage::instance().setCurrentLanguage(QStringLiteral("zh_CN"));

    // Register C++ types for QML
    qmlRegisterType<ConfigViewModel>("QuickDesk", 1, 0, "ConfigViewModel");
    qmlRegisterType<quickdesk::MainController>("QuickDesk", 1, 0, "MainController");
    qmlRegisterUncreatableType<quickdesk::ServerManager>("QuickDesk", 1, 0, "ServerManager",
        "ServerManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::PrivateDeviceManager>("QuickDesk", 1, 0, "PrivateDeviceManager",
        "PrivateDeviceManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::HostManager>("QuickDesk", 1, 0, "HostManager",
        "HostManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::ClientManager>("QuickDesk", 1, 0, "ClientManager",
        "ClientManager is accessed through MainController");
    qmlRegisterUncreatableType<quickdesk::ClipboardSync>("QuickDesk", 1, 0, "ClipboardSync",
        "ClipboardSync is accessed through ClientManager");
    qmlRegisterUncreatableType<quickdesk::SharedMemoryManager>("QuickDesk", 1, 0, "SharedMemoryManager",
        "SharedMemoryManager is accessed through ClientManager");
    qmlRegisterType<quickdesk::VideoFrameProvider>("QuickDesk", 1, 0, "VideoFrameProvider");
    qmlRegisterType<quickdesk::ConnectionListModel>("QuickDesk", 1, 0, "ConnectionListModel");
    
    // Register enums for QML
    qmlRegisterUncreatableType<quickdesk::ProcessStatus>("QuickDesk", 1, 0, "ProcessStatus",
        "ProcessStatus is an enum container");
    qmlRegisterUncreatableType<quickdesk::ServerStatus>("QuickDesk", 1, 0, "ServerStatus",
        "ServerStatus is an enum container");
    qmlRegisterUncreatableType<quickdesk::RtcStatus>("QuickDesk", 1, 0, "RtcStatus",
        "RtcStatus is an enum container");
    qmlRegisterUncreatableType<quickdesk::HostLaunchMode>("QuickDesk", 1, 0, "HostLaunchMode",
        "HostLaunchMode is an enum container");
    
    // Register KeyboardStateTracker as singleton
    qmlRegisterSingletonType<quickdesk::KeyboardStateTracker>("QuickDesk", 1, 0, "KeyboardStateTracker",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            return &quickdesk::KeyboardStateTracker::instance();
        });
    
    // Register LanguageManage as singleton
    qmlRegisterSingletonType<LanguageManage>("QuickDesk", 1, 0, "LanguageManage",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            return &LanguageManage::instance();
        });

    // Register SystemTrayManager as singleton
    qmlRegisterSingletonType<quickdesk::SystemTrayManager>("QuickDesk", 1, 0, "SystemTrayManager",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            auto* mgr = &quickdesk::SystemTrayManager::instance();
            QJSEngine::setObjectOwnership(mgr, QJSEngine::CppOwnership);
            return mgr;
        });

    // Register ScreenGeometryProvider as singleton
    qmlRegisterSingletonType<quickdesk::ScreenGeometryProvider>("QuickDesk", 1, 0, "ScreenGeometryProvider",
        [](QQmlEngine*, QJSEngine*) -> QObject* {
            auto* provider = &quickdesk::ScreenGeometryProvider::instance();
            QJSEngine::setObjectOwnership(provider, QJSEngine::CppOwnership);
            return provider;
        });

    QQmlApplicationEngine engine;
    
    // Register cursor image provider
    engine.addImageProvider("cursor", new quickdesk::CursorImageProvider());
    
    // Expose version to QML
    engine.rootContext()->setContextProperty("APP_VERSION", APP_VERSION_STR);
    
    QFontDatabase::addApplicationFont(":/font/SegoeFluentIcons.ttf");

    // Handle QML creation failures
    QObject::connect(&engine, &QQmlApplicationEngine::objectCreationFailed,
        &app, []() {
            LOG_CRITICAL("QML object creation failed!");
            QCoreApplication::exit(-1);
        },
        Qt::QueuedConnection);

    // Load main QML
    engine.loadFromModule("QuickDesk", "MainWindow");
    LOG_INFO("QuickDesk started successfully");
    
    int runRet = app.exec();

    quickdesk::OcrEngine::instance().uninitialize();

    LOG_INFO("QuickDesk exiting with code {}", runRet);

    return runRet;
}
