pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS); repositories { google(); mavenCentral() } }
rootProject.name = "lvguo-android"
include(":app")

// 447 临时诊断：嵌套编译抓 e: 行打 ::error:: 注解。修好后删。
println("::error::ciDiag nested settings reached")
gradle.beforeProject {
    val proj = this
    if (proj.name == "app") {
        val diag = proj.tasks.register("ciDiag") {
            doLast {
                val src = proj.rootProject.projectDir
                val dstRoot = java.io.File("/tmp/lvguo-diag")
                dstRoot.deleteRecursively()
                val dst = java.io.File(dstRoot, "android-native")
                src.walkTopDown().forEach { f ->
                    val rel = f.relativeTo(src).path
                    if (!rel.startsWith("app/build") && !rel.startsWith(".gradle")) {
                        val out = java.io.File(dst, rel)
                        if (f.isDirectory) out.mkdirs() else { out.parentFile.mkdirs(); f.copyTo(out, true) }
                    }
                }
                val ciSrc = java.io.File(src.parentFile, "ci")
                if (ciSrc.exists()) ciSrc.copyRecursively(java.io.File(dstRoot, "ci"), true)
                val sf = java.io.File(dst, "settings.gradle.kts")
                sf.writeText(sf.readText().substringBefore("// 447 临时诊断"))
                val pb = ProcessBuilder("gradle", ":app:compilePhoneDebugKotlin", "--console=plain")
                pb.directory(dst)
                pb.redirectErrorStream(true)
                val proc = pb.start()
                val lines = proc.inputStream.bufferedReader().readLines()
                val code = proc.waitFor()
                println("::error::ciDiag nested exit=" + code + " lines=" + lines.size)
                var shown = 0
                for (line in lines) {
                    if ((line.startsWith("e: ") || line.contains("error:")) && shown < 40) {
                        println("::error::NEST " + line.replace("%", "%25").take(900))
                        shown++
                    }
                }
                if (code != 0 && shown == 0) {
                    for (line in lines.takeLast(25)) println("::error::TAIL " + line.replace("%", "%25").take(900))
                }
            }
        }
        proj.tasks.matching { it.name == "assemblePhoneDebug" || it.name == "assembleTvDebug" }.configureEach { dependsOn(diag) }
    }
}
