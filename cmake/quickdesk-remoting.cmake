include(FetchContent)

set(QUICKDESK_REMOTING_PACKAGE_URL "" CACHE STRING
    "Override the platform-specific QuickDesk Remoting release archive")
set(remoting_package "${QUICKDESK_REMOTING_PACKAGE_URL}")
if(NOT remoting_package)
    set(remoting_release https://github.com/barry-ran/quickdesk-remoting/releases/download/v1.0.4)
    if(WIN32)
        set(remoting_package ${remoting_release}/Windows-${QD_CPU_ARCH}.zip)
    elseif(APPLE)
        set(remoting_package ${remoting_release}/Mac-${QD_CPU_ARCH}.zip)
    endif()
endif()

# 如果FetchContent下载的顶级目录包含CMakeLists.txt文件，则调用add_subdirectory()将其添加到主构建中。
# 没有CMakeLists.txt文件也没问题，这允许仅使用FetchContent下载内容而不添加到构建流程中（例如导入外部构建好的二进制）
# FetchContent_Declare是配置阶段就去下载，所以URL不能使用生成器表达式，因为生成器表达式是在生成阶段才确定的
FetchContent_Declare(
    quickdesk-remoting
    URL             "${remoting_package}"
    SOURCE_DIR      ${CMAKE_CURRENT_SOURCE_DIR}/3rdparty/quickdesk-remoting/${QD_CPU_ARCH}
)
FetchContent_MakeAvailable(quickdesk-remoting)
FetchContent_GetProperties(quickdesk-remoting)