pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS); repositories { google(); mavenCentral() } }
rootProject.name = "lvguo-android"
include(":app")

// 446 临时诊断：日志监听抓编译 e: 行打 ::error:: 注解。修好后删。
println("::error::ciDiag settings reached")
gradle.beforeProject {
    val proj = this
    try {
        val lm = proj.logging
        val addM = lm.javaClass.methods.firstOrNull { it.name == "addOutputEventListener" }
        println("::error::ciDiag listener method=" + addM)
        if (addM != null) {
            val iface = addM.parameterTypes[0]
            val handler = object : java.lang.reflect.InvocationHandler {
                override fun invoke(proxy: Any?, method: java.lang.reflect.Method, args: Array<out Any>?): Any? {
                    if (method.name == "onOutput" && args != null && args.isNotEmpty()) {
                        val ev = args[0]
                        var msg = ""
                        try { msg = ev.javaClass.getMethod("getMessage").invoke(ev)?.toString() ?: "" } catch (t: Throwable) {}
                        if (msg.isEmpty()) {
                            try {
                                val spans = ev.javaClass.getMethod("getSpans").invoke(ev) as? Iterable<*>
                                val sb = StringBuilder()
                                if (spans != null) for (sp in spans) {
                                    try { sb.append(sp?.javaClass?.getMethod("getText")?.invoke(sp)?.toString() ?: "") } catch (t: Throwable) {}
                                }
                                msg = sb.toString()
                            } catch (t: Throwable) {}
                        }
                        if (msg.contains("e: ") || msg.contains("error:") || msg.contains("Unresolved") || msg.contains("Cannot")) {
                            println("::error::LOG " + msg.replace("%", "%25").replace("\n", " | ").take(900))
                        }
                    }
                    return null
                }
            }
            val proxy = java.lang.reflect.Proxy.newProxyInstance(iface.classLoader, arrayOf(iface), handler)
            addM.invoke(lm, proxy)
        }
    } catch (t: Throwable) {
        println("::error::ciDiag listener failed " + t)
    }
}
