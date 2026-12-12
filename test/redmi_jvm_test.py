"""Run the pure Kotlin Redmi protocol regression without Android debug dependencies."""

import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "android/app/src"


class RedmiJvmTest(unittest.TestCase):
    def test_redmi_protocol(self):
        cache = Path(os.environ.get("GRADLE_USER_HOME", Path.home() / ".gradle")) / "caches/modules-2/files-2.1"
        version = "2.2.21"
        dependencies = [
            ("org.jetbrains.kotlin", f"kotlin-compiler-embeddable/{version}"),
            ("org.jetbrains.kotlin", f"kotlin-stdlib/{version}"),
            ("org.jetbrains.kotlin", f"kotlin-script-runtime/{version}"),
            ("org.jetbrains.kotlin", f"kotlin-daemon-embeddable/{version}"),
            ("org.jetbrains.kotlin", "kotlin-reflect/1.6.10"),
            ("org.jetbrains.kotlinx", "kotlinx-coroutines-core-jvm/1.8.0"),
        ]

        def cached(group, artifact):
            paths = sorted((cache / group / artifact).glob("*/*.jar"))
            self.assertTrue(paths, f"Required cached JVM dependency missing: {group}/{artifact}")
            return str(paths[0])

        compiler = [cached(*dependency) for dependency in dependencies]
        annotations = sorted((cache / "org.jetbrains/annotations").glob("*/*/*.jar"),
                             key=lambda p: tuple(map(int, re.findall(r"\d+", p.parents[1].name))))
        self.assertTrue(annotations, "Required cached JetBrains annotations missing")
        compiler.append(str(annotations[-1]))
        libs = os.pathsep.join([compiler[1], cached("junit", "junit/4.13.2"),
                               cached("org.hamcrest", "hamcrest-core/1.3")])
        java_home = os.environ.get("JAVA_HOME")
        java = str(Path(java_home) / "bin/java") if java_home else "java"
        with tempfile.TemporaryDirectory(prefix="wirehelm-redmi-jvm-") as classes:
            kotlin = "kotlin/com/example/remote_control"
            subprocess.run([java, "-cp", os.pathsep.join(compiler), "org.jetbrains.kotlin.cli.jvm.K2JVMCompiler",
                            "-no-stdlib", "-no-reflect", "-classpath", libs, "-d", classes,
                            str(SOURCE / "main" / kotlin / "RedmiBudsProtocol.kt"),
                            str(SOURCE / "test" / kotlin / "RedmiBudsProtocolTest.kt")],
                           check=True, timeout=90)
            subprocess.run([java, "-cp", os.pathsep.join([libs, classes]), "org.junit.runner.JUnitCore",
                            "com.example.remote_control.RedmiBudsProtocolTest"], check=True, timeout=15)


if __name__ == "__main__":
    unittest.main()
