"""Unit tests for compare_prompts: the frontmatter rule, the join order and what counts as a difference."""
import unittest

import compare_prompts as cp

FRONT = '---\nname: a\ndescription: "x"\nuse: system\n---\n\n'


def module(name, content, order=30, layer=None, agent=None):
    labels = {}
    if layer:
        labels[cp.LAYER_LABEL] = layer
    if agent:
        labels[cp.AGENT_LABEL] = agent
    return {"kind": "PromptModule", "metadata": {"name": name, "labels": labels},
            "spec": {"order": order, "content": content}}


def agent(name, refs):
    return {"kind": "Agent", "metadata": {"name": name}, "spec": {"promptRefs": refs}}


def skill(content):
    return {"kind": "Skill", "metadata": {"name": "s"}, "spec": {"description": "d", "order": 100, "content": content}}


class StripFrontmatterTest(unittest.TestCase):
    def test_removes_the_frontmatter_and_one_blank_line(self):
        self.assertEqual("DEFINE DOMAIN x\n", cp.strip_frontmatter(FRONT + "DEFINE DOMAIN x\n"))

    def test_keeps_a_second_blank_line(self):
        self.assertEqual("\nbody\n", cp.strip_frontmatter(FRONT + "\nbody\n"))

    def test_text_without_frontmatter_is_unchanged(self):
        self.assertEqual("DEFINE DOMAIN x\n", cp.strip_frontmatter("DEFINE DOMAIN x\n"))

    def test_a_horizontal_rule_later_in_the_text_stays(self):
        text = FRONT + "one\n---\ntwo\n"
        self.assertEqual("one\n---\ntwo\n", cp.strip_frontmatter(text))

    def test_empty_frontmatter(self):
        self.assertEqual("body\n", cp.strip_frontmatter("---\n---\nbody\n"))

    def test_frontmatter_only(self):
        self.assertEqual("", cp.strip_frontmatter("---\nname: a\n---"))

    def test_an_unclosed_frontmatter_is_an_error(self):
        with self.assertRaises(ValueError):
            cp.strip_frontmatter("---\nname: a\nbody\n")


class JoinOrderTest(unittest.TestCase):
    def test_layer_comes_before_order(self):
        docs = [module("late-crew", "c", order=50), module("early-agent", "a", order=5, layer="agent", agent="x")]
        joined = cp.system_prompt(cp.read([agent("x", ["early-agent", "late-crew"])] + docs), "x")
        self.assertEqual(["late-crew", "early-agent"], [n for n, _ in joined])

    def test_order_then_name_within_a_layer(self):
        docs = [agent("x", ["b", "a", "c"]), module("b", "b", order=10), module("a", "a", order=10),
                module("c", "c", order=5)]
        self.assertEqual(["c", "a", "b"], [n for n, _ in cp.system_prompt(cp.read(docs), "x")])

    def test_a_module_labelled_for_the_agent_joins_without_a_ref(self):
        docs = [agent("x", ["a"]), module("a", "A", order=10), module("m", "M", order=5, layer="agent", agent="x"),
                module("other", "O", layer="agent", agent="y")]
        self.assertEqual(["a", "m"], [n for n, _ in cp.system_prompt(cp.read(docs), "x")])


class CompareTest(unittest.TestCase):
    def reading(self, *docs):
        return cp.read(list(docs))

    def test_the_same_text_with_and_without_frontmatter_is_identical(self):
        old = self.reading(agent("x", ["m"]), module("m", "DEFINE DOMAIN m\n"))
        new = self.reading(agent("x", ["m"]), module("m", FRONT + "DEFINE DOMAIN m\n", layer="agent", agent="x"))
        self.assertEqual([], cp.compare(old, new))

    def test_a_changed_word_is_a_difference(self):
        old = self.reading(agent("x", ["m"]), module("m", "ASSERT you check\n"))
        new = self.reading(agent("x", ["m"]), module("m", FRONT + "ASSERT you check!\n"))
        self.assertTrue(cp.compare(old, new))

    def test_a_changed_join_order_is_a_difference(self):
        refs = agent("x", ["a", "b"])
        old = self.reading(refs, module("a", "A\n", order=5), module("b", "B\n", order=10))
        new = self.reading(refs, module("a", "A\n", order=5, layer="agent", agent="x"), module("b", "B\n", order=10))
        self.assertTrue(cp.compare(old, new))

    def test_a_changed_order_number_is_a_difference(self):
        old = self.reading(module("m", "M\n", order=36))
        new = self.reading(module("m", "M\n", order=37))
        self.assertTrue(cp.compare(old, new))

    def test_a_module_no_agent_loads_is_compared_too(self):
        old = self.reading(module("ratify", "R\n"))
        new = self.reading(module("ratify", "R2\n"))
        self.assertTrue(cp.compare(old, new))

    def test_a_changed_skill_is_a_difference(self):
        self.assertTrue(cp.compare(self.reading(skill("C\n")), self.reading(skill("C2\n"))))

    def test_an_agent_module_loaded_by_another_agent_is_reported(self):
        new = self.reading(agent("y", ["m"]), module("m", "M\n", layer="agent", agent="x"))
        self.assertEqual(["module m is labelled for agent x and loaded by y"], cp.misplaced(new))


if __name__ == "__main__":
    unittest.main()
