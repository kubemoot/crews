package server

import "testing"

func TestAServerNamedCatalogNamesItOnEveryCallAndCarriesItIntoAScopedCatalog(t *testing.T) {
	g := newStubGateway(t)
	catalog := NewGatewayCatalog(g.srv.URL, true).OnServer("oreilly-person-mcp")

	if _, err := catalog.Search(m{"query": "x"}); err != nil {
		t.Fatal(err)
	}
	equal(t, "oreilly-person-mcp", g.body["server"])

	scoped := catalog.Scoped(m{"conversationId": "conv-a", "principalId": "p-alice"})
	if _, err := scoped.Search(m{"query": "x"}); err != nil {
		t.Fatal(err)
	}
	equal(t, "oreilly-person-mcp", g.body["server"])
	equal(t, "/tools/search_oreilly_content/call", g.path)
}

func TestACatalogWithNoServerNamedSendsNone(t *testing.T) {
	g := newStubGateway(t)

	if _, err := g.catalog().Search(m{"query": "x"}); err != nil {
		t.Fatal(err)
	}
	_, named := g.body["server"]
	isTrue(t, !named, "no server field")
}

func TestOnServerLeavesTheCatalogItWasCalledOnUnnamed(t *testing.T) {
	g := newStubGateway(t)
	plain := NewGatewayCatalog(g.srv.URL, false)
	_ = plain.OnServer("oreilly-mcp")

	if _, err := plain.Search(m{"query": "x"}); err != nil {
		t.Fatal(err)
	}
	_, named := g.body["server"]
	isTrue(t, !named, "the original catalog names no server")
}
