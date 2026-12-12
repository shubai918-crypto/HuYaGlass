// CI 抗限流：把镜像插到所有仓库列表最前面（含 included build / buildscript）
val mirrorUrls = listOf(
    "https://maven.aliyun.com/repository/public",
    "https://maven.aliyun.com/repository/google",
    "https://maven.aliyun.com/repository/gradle-plugin",
    "https://repo.huaweicloud.com/repository/maven/",
)

fun RepositoryHandler.injectMirrors() {
    val existing = toList()
    clear()
    mirrorUrls.forEach { u -> maven { url = uri(u) } }
    existing.forEach { add(it) }
}

beforeSettings {
    pluginManagement.repositories.injectMirrors()
    @Suppress("UnstableApiUsage")
    dependencyResolutionManagement.repositories.injectMirrors()
}

allprojects {
    buildscript.repositories.injectMirrors()
    repositories.injectMirrors()
}
