import unittest
import execute

class Execution(unittest.TestCase):
    def setUp(self):
        self.tokens = [x*64 for x in 'abcd']
        repo, news, system, user = self.tokens
        self.report = dict(doctor=dict(state='clear'), cache=dict(state='clear'),
            repository_plan=dict(state='clear', id=repo, additions=1, removals=0, native_config_attention=[]),
            arch_news=dict(state='clear', digest=news),
            flatpak_plan=dict(state='clear', scopes=[
                dict(scope=name, id=token, plan=[1,name,'state',[1]],needs_attention=False)
                for name, token in [('user',user),('system:default',system)]]))

    def test_order(self):
        actions = execute.stages(self.tokens,self.report)
        self.assertEqual([x[0] for x in actions],['sistema','system:default','user'])
        self.assertEqual(actions[0][2][2:],self.tokens[:2])

    def test_drift(self):
        for i in range(4):
            changed = self.tokens.copy()
            changed[i] = 'e'*64
            with self.assertRaises(ValueError):
                execute.stages(changed,self.report)

    def test_partial(self):
        calls = []
        def call(args,timeout=None):
            calls.append(args)
            if timeout: return self.report
            return dict(state='applied',id=args[2],scope='user')
        with self.assertRaises(ValueError):
            execute.run(self.tokens,call)
        self.assertEqual(len(calls),3)

    def test_pre_transaction_download_failure_stops_all_later_scopes(self):
        calls=[]
        def call(args,timeout=None):
            calls.append(args)
            if timeout: return self.report
            raise execute.PreTransactionDownloadError("package retrieval")
        with self.assertRaises(execute.PreTransactionDownloadError):
            execute.run(self.tokens,call)
        self.assertEqual(len(calls),2)

    def test_download_exit_code_is_specific_to_commit_helper(self):
        from unittest.mock import patch
        from subprocess import CompletedProcess
        with patch.object(execute.subprocess,"run",return_value=CompletedProcess([],6,b"")):
            with self.assertRaises(execute.PreTransactionDownloadError):
                execute.invoke(["/usr/bin/pkexec",execute.LIB+"software-commit",*self.tokens[:2]])
            with self.assertRaises(ValueError) as err:
                execute.invoke(["/usr/bin/ayusos-flatpak-plan","--apply-user-plan",self.tokens[3]])
            self.assertNotIsInstance(err.exception,execute.PreTransactionDownloadError)

    def test_index_failure_from_preflight_stops_before_all_stages(self):
        calls=[]
        report=self.report.copy()
        report["repository_plan"]=dict(state="failed",reason="repository-index-download")
        def call(args,timeout=None):
            calls.append(args)
            return report
        with self.assertRaisesRegex(execute.PreTransactionDownloadError,"index retrieval"):
            execute.run(self.tokens,call)
        self.assertEqual(len(calls),1)

    def test_index_exit_is_specific_to_commit_helper(self):
        from unittest.mock import patch
        from subprocess import CompletedProcess
        with patch.object(execute.subprocess,"run",return_value=CompletedProcess([],7,b"")):
            with self.assertRaisesRegex(execute.PreTransactionDownloadError,"index retrieval"):
                execute.invoke(["/usr/bin/pkexec",execute.LIB+"software-commit",*self.tokens[:2]])
            with self.assertRaises(ValueError) as exc:
                execute.invoke(["/usr/bin/ayusos-flatpak-plan","--apply-user-plan",self.tokens[3]])
            self.assertNotIsInstance(exc.exception,execute.PreTransactionDownloadError)

    def test_duplicate(self):
        scopes = self.report['flatpak_plan']['scopes']
        scopes.append(scopes[0])
        with self.assertRaises(ValueError):
            execute.stages(self.tokens,self.report)


class Review(unittest.TestCase):
    def test_templates(self):
        from pathlib import Path
        import tempfile
        import json
        from review import scan
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            state=root/'state'
            path='/etc/pacman.d/mirrorlist'
            target=root/path[1:]
            target.parent.mkdir(parents=True)
            target.write_text('Server = official')
            for suffix, data, expected in [
                ('.pacnew','Server = changed', True),('.pacnew','# nothing',True),
                ('.pacnew','Server = official',False),('.pacsave','Server = official',True)]:
                name=path+suffix
                (root/name[1:]).write_text(data)
                for _ in range(2):
                    scan(state,[name],root)
                    self.assertEqual(json.loads((state/'pendientes.json').read_text()), [name] if expected else [])
            self.assertEqual(len(list((state/'archivo').iterdir())),4)
            self.assertEqual(target.read_text(),'Server = official')
            proposal=root/(path[1:]+'.pacnew')
            proposal.unlink()
            proposal.symlink_to(target)
            scan(state,[path+'.pacnew'],root)
            self.assertEqual(json.loads((state/'pendientes.json').read_text()),[path+'.pacnew'])

if __name__ == "__main__":
    unittest.main()
