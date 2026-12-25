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

    def test_duplicate(self):
        scopes = self.report['flatpak_plan']['scopes']
        scopes.append(scopes[0])
        with self.assertRaises(ValueError):
            execute.stages(self.tokens,self.report)

if __name__ == '__main__':
    unittest.main()
