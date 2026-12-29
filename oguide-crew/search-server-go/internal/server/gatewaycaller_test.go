package server

import (
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

const callerCanary = "caller-token-canary-5e19"

func tokenFile(t *testing.T, content string) string {
	t.Helper()
	path := filepath.Join(t.TempDir(), "token")
	writeToken(t, path, content)
	return path
}

func writeToken(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestTheTokenIsSentAndReadAgainForEachRequest(t *testing.T) {
	g := newStubGateway(t)
	path := tokenFile(t, "first-token\n")
	catalog := g.catalog().WithTokenFile(path)
	for _, token := range []string{"first-token", "renewed-token"} {
		writeToken(t, path, token+"\n")
		if _, err := catalog.Search(m{"query": "x"}); err != nil {
			t.Fatal(err)
		}
		equal(t, "Bearer "+token, g.header.Get("Authorization"))
	}
}

func TestTheTokenStaysOnAScopedAndNamedCatalog(t *testing.T) {
	g := newStubGateway(t)
	catalog := NewGatewayCatalog(g.srv.URL, true).WithTokenFile(tokenFile(t, callerCanary)).OnServer("oreilly-mcp")
	if _, err := catalog.Scoped(map[string]any{keyConversationID: "c"}).Search(m{"query": "x"}); err != nil {
		t.Fatal(err)
	}
	equal(t, "Bearer "+callerCanary, g.header.Get("Authorization"))
}

func TestWithNoTokenFileNoHeaderIsSent(t *testing.T) {
	g := newStubGateway(t)
	if _, err := g.catalog().WithTokenFile("").Search(m{"query": "x"}); err != nil {
		t.Fatal(err)
	}
	equal(t, "", g.header.Get("Authorization"))
}

func TestAnUnusableTokenFileSendsNothingAndNamesNeitherTokenNorPath(t *testing.T) {
	missing := filepath.Join(t.TempDir(), "absent")
	for name, path := range map[string]string{"missing": missing, "empty": tokenFile(t, "\n"),
		"two lines": tokenFile(t, callerCanary+"\nmore")} {
		g := newStubGateway(t)
		found := searchError(t, g.catalog().WithTokenFile(path))
		equal(t, "", g.path, name+": no request")
		contains(t, found.Msg, "could not read its identity")
		isTrue(t, !strings.Contains(found.Msg, callerCanary) && !strings.Contains(found.Msg, path), name)
	}
}

func TestAGatewayRefusalIsToldApartFromAnEntitlementRefusal(t *testing.T) {
	const who = "system:serviceaccount:n:search-mcp-caller"
	cases := []struct {
		status     int
		said, want string
	}{
		{403, "refused: " + who + " is not a caller of this gateway; an agent runs as its crew's agent account",
			"not allowed to use its tool gateway"},
		{403, "refused: " + who + " is the namespace's default account, which is never a caller; an agent needs it",
			"not allowed to use its tool gateway"},
		{403, "refused: tool t of server s is not in the tool list of " + who, "to use this O'Reilly tool"},
		{403, "refused: tool t was called with a discussion folder of another namespace or crew than " + who + "'s",
			"reach this discussion's data"},
		{403, "refused: something new", "refused the search service's request"},
		{401, "refused: the request carries no ServiceAccount token", "did not accept the search service's identity"},
	}
	for _, c := range cases {
		g := newStubGateway(t)
		g.status, g.reply = c.status, m{"error": c.said}
		found := searchError(t, g.catalog())
		isTrue(t, !found.Entitlement, "not an entitlement error: "+c.said)
		contains(t, found.Msg, c.want)
		for _, word := range []string{"agent", "Moot", "crew", who} {
			isTrue(t, !strings.Contains(found.Msg, word), "the message names "+word)
		}
		equal(t, 1, g.calls, "no retry")
	}
}

func TestA403ThatTheGatewayDidNotWriteStaysAnEntitlementError(t *testing.T) {
	for _, raw := range []string{`{"error":"forbidden"}`, `{"error":7}`, `not json`} {
		g := newStubGateway(t)
		g.status, g.raw = http.StatusForbidden, raw
		isTrue(t, searchError(t, g.catalog()).Entitlement, raw)
	}
}

func TestARefusedExpertCallSaysItIsTheGateway(t *testing.T) {
	g := newStubGateway(t)
	g.status, g.reply = http.StatusForbidden, m{"error": "refused: tool t of server s is not in the tool list of x"}
	text, failed := askResult(t, g.catalog(), "get_citation", `{"product_id":"1","offset":0}`)
	isTrue(t, failed, "an error")
	contains(t, text, "Expert tools could not answer: the tool gateway does not allow")
}
