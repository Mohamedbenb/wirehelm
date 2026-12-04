import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

WORKER = Path(__file__).resolve().parents[1] / "assets/desktop/model_jobs.py"
spec = importlib.util.spec_from_file_location("model_jobs", WORKER)
jobs = importlib.util.module_from_spec(spec)
spec.loader.exec_module(jobs)


class WorkerTests(unittest.TestCase):
    def test_compaction_summarizes_old_turns_once_and_preserves_original(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            for n in range(1,6):
                jobs.save(folder / f"{n:09d}.json", {"turn":n, "prompt":"測"*900, "answer":f"result {n}", "state":"complete"})
            prompt = "Which result came last?"
            with patch.object(jobs, "ask", return_value={"content":"Previous findings"}) as ask:
                ctx = jobs.context(folder, {"turn":6, "prompt":prompt}, "model", "5m")
                self.assertLessEqual(jobs.size(ctx), jobs.input_budget(jobs.CTX))
                self.assertEqual(ctx[-1]["content"], prompt)
                self.assertIn("result 5", str(ctx))
                ask.reset_mock()
                jobs.context(folder, {"turn":6, "prompt":prompt}, "model", "5m")
                ask.assert_not_called()
            self.assertIn("測", jobs.diagnostic("read_turn", {"turn":1,"offset":0}, folder))
            self.assertEqual(len(jobs.turns(folder)),5)
            with self.assertRaises(ValueError):
                jobs.context(folder, {"turn":6,"prompt":"x"*jobs.input_budget(jobs.CTX)},"model","5m")

    def test_detached_job_reconnect_idempotency_actions_and_deferred_unload(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            # The production worker is a separate process. Substitute only Ollama.
            script = root / "worker.py"
            source = WORKER.read_text().replace('ROOT = Path.home() / ".local/state/wirehelm/model-jobs"', f'ROOT = Path({str(root / "jobs")!r})')
            script.write_text(source.replace('if __name__ == "__main__":', '''
def api(endpoint, payload=None):
    if endpoint == "generate":
        (ROOT.parent/"memory").write_text(str(payload["keep_alive"]))
        return {}
    if payload["messages"][-1]["role"] == "tool":
        return {"message":{"content":"Disk checked"}}
    for _ in range(500):
        if (ROOT.parent/"release").exists(): break
        time.sleep(.01)
    return {"message":{"tool_calls":[{"function":{"name":"disk_space","arguments":{}}}]}}
if __name__ == "__main__":'''))
            def call(**obj):
                return json.loads(subprocess.check_output([sys.executable, str(script)],
                    input=json.dumps(obj),text=True,timeout=8))
            cid = "a"*32
            req = dict(op="send",id=cid,token="b"*32,prompt="Check disk",model="model",keep="15m",ctx=24000)
            self.assertEqual(call(**req)["id"],cid)
            self.assertEqual(call(**req)["id"],cid)
            self.assertIn("already running",call(**{**req,"token":"c"*32})["error"])
            self.assertEqual(call(op="list")["jobs"][0]["state"],"running")
            self.assertIn("after",call(op="unload",model="model")["status"])
            (root/"release").touch()
            for _ in range(40):
                state=call(op="get",id=cid)
                if state["state"]=="complete" and (root/"memory").exists(): break
                time.sleep(.04)
            self.assertEqual(state["count"],1)
            self.assertEqual(state["turns"][0]["ctx"], 24000)
            self.assertEqual(state["turns"][0]["answer"],"Disk checked")
            action=state["turns"][0]["actions"][0]
            self.assertEqual(action["state"],"complete")
            self.assertIn("free",Path(action["log"]).read_text())
            self.assertEqual((root/"memory").read_text(),"0")
            self.assertEqual(call(op="load",model="model",keep="15m")["status"],"Loaded")
            self.assertEqual((root/"memory").read_text(),"15m")

    def test_agent_lists_then_reads_project_and_records_each_action(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            project = base / "project"
            project.mkdir()
            (project / "README.md").write_text("Actual project purpose")
            (project / ".env").write_text("hidden sentinel")
            (base / "external").write_text("outside sentinel")
            (project / "alias").symlink_to(base / "external")
            path = base / "000000001.json"
            jobs.save(path, {"turn": 1, "model": "test", "prompt": "What is inside project?",
                             "actions": [], "state": "running"})
            replies = [
                {"content": '{"name":"list_directory","arguments":{"path":"."}}'},
                {"tool_calls": [{"function": {"name": "read_file", "arguments": {"path": "README.md"}}}]},
                {"content": "Based on README.md"},
            ]
            with patch.object(jobs, "project_root", return_value=project), patch.object(
                    jobs, "ask", side_effect=replies) as ask:
                jobs.execute(path)
                self.assertIn("Actual project purpose", str(ask.call_args.args[2]))
                self.assertIn("README.md:1:", jobs.diagnostic(
                    "search_files", {"path": ".", "query": "purpose"}, base))
                for target in ("alias", ".env", "../external"):
                    with self.assertRaises(ValueError):
                        jobs.diagnostic("read_file", {"path": target}, base)
            result = jobs.read(path)
            self.assertEqual(result["state"], "complete")
            self.assertEqual([a["name"] for a in result["actions"]], ["list_directory", "read_file"])
            self.assertIn("Actual project purpose", Path(result["actions"][1]["log"]).read_text())

    def test_qwen_text_tool_calls_require_the_entire_message(self):
        call = '{"name":"disk_space","arguments":{}}'
        for text in (call, "```json\n" + call + "\n```", "[" + call + "]"):
            self.assertEqual(jobs.calls_from({"content": text})[0]["function"]["name"], "disk_space")
        self.assertFalse(jobs.calls_from({"content": "Example: " + call}))

    def test_stop_retry_and_independent_second_opinion(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            script = root / "worker.py"
            source = WORKER.read_text().replace('ROOT = Path.home() / ".local/state/wirehelm/model-jobs"', f'ROOT = Path({str(root / "jobs")!r})')
            script.write_text(source.replace('if __name__ == "__main__":', """
def api(endpoint, payload=None):
    (ROOT.parent/"last.json").write_text(json.dumps(payload))
    if not (ROOT.parent/"release").exists():
        time.sleep(20)
    return {"message":{"content": "Answer from " + payload["model"]}, "prompt_eval_count":123}
if __name__ == "__main__":"""))
            cid = "d"*32

            def call(**request):
                response = subprocess.check_output([sys.executable, str(script)],
                    input=json.dumps({"id": cid, **request}), text=True, timeout=5)
                return json.loads(response)

            def settled():
                for _ in range(30):
                    result = call(op="get")
                    if result["state"] not in ("running", "stopping"):
                        return result
                    time.sleep(.04)
                self.fail("Worker did not settle")

            options = {"model":"primary", "keep":"5m", "ctx":8192}
            self.assertEqual(call(op="send", token="a"*32, prompt="Original request", **options)["id"], cid)
            call(op="stop", turn=1)
            self.assertEqual(settled()["state"], "stopped")
            (root/"release").touch()
            self.assertEqual(call(op="retry", turn=1, token="b"*32, **options)["id"], cid)
            primary = settled()["turns"][-1]
            self.assertEqual(primary["retry_of"], 1)
            self.assertEqual(primary["prompt_tokens"], 123)

            opinion = {"op":"opinion", "turn":2, "token":"c"*32, **options}
            self.assertIn("different model", call(**opinion)["error"])
            opinion["model"] = "reviewer"
            self.assertEqual(call(**opinion)["id"], cid)
            result = settled()
            reviewer = result["turns"][-1]
            self.assertEqual(reviewer["opinion_of"], 2)
            self.assertEqual(reviewer["answer"], "Answer from reviewer")
            self.assertEqual(result["settings"], {"model":"primary", "ctx":8192})
            request = json.loads((root/"last.json").read_text())
            self.assertEqual(request["messages"][-1]["content"], "Original request")
            self.assertNotIn("Answer from primary", str(request["messages"]))

    def test_unknown_tools_and_invalid_log_references_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            for name,args in [("shell",{}),("read_job_log",{"turn":"../","action":1,"offset":0}),("disk_space",{"cmd":"other"})]:
                with self.assertRaises(ValueError):
                    jobs.diagnostic(name,args,Path(tmp))


if __name__ == "__main__":
    unittest.main()
