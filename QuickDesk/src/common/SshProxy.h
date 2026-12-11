// Copyright 2026 QuickDesk Authors
#pragma once

#include <QCoreApplication>
#include <QFileInfo>
#include <QRegularExpression>
#include <QStandardPaths>
#include <QString>

namespace quickdesk {

inline bool isSshDeviceId(const QString& deviceId)
{
    static const QRegularExpression pattern(QStringLiteral("\\A[0-9]{9}\\z"));
    return pattern.match(deviceId).hasMatch();
}

inline QString findSshProxyHelper()
{
#ifdef Q_OS_WIN
    const QString name = QStringLiteral("quickdesk-ssh.exe");
#else
    const QString name = QStringLiteral("quickdesk-ssh");
#endif
    const QFileInfo bundled(QCoreApplication::applicationDirPath() + QLatin1Char('/') + name);
    if (bundled.isFile() && bundled.isExecutable()) {
        return bundled.absoluteFilePath();
    }
    return QStandardPaths::findExecutable(name);
}

} // namespace quickdesk
