package server

// How the server presents itself to the crew's MCP gateway, and what it says when the gateway
// refuses it. The gateway admits a request by the caller's ServiceAccount token. The operator mounts
// that token in the server's pod and names its file in KUBEMOOT_GATEWAY_TOKEN_FILE. It is the
// server's identity toward the gateway only: it is no O'Reilly credential, and it goes nowhere else.

import (
	"net/http"
	"os"
	"strings"
)

// refusalPrefix starts the sentence of every refusal the gateway itself writes. A 401 or 403
// without it is not the gateway's own.
const refusalPrefix = "refused: "

const refusalAdvice = ". This is a setting of this installation, not the person's O'Reilly account. " +
	"Nothing was retrieved; say so, do not answer from memory, and suggest asking whoever runs this " +
	"assistant to check the search service's access"

// gatewayRefusals turns the gateway's own sentence into one the person asking can act on. The first
// marker the sentence holds wins.
var gatewayRefusals = []struct{ marker, reason string }{
	{"is not in the tool list of", "the tool gateway does not allow the search service to use this O'Reilly tool"},
	{"discussion folder", "the tool gateway does not allow the search service to reach this discussion's data"},
	{"caller of this gateway", "the search service is not allowed to use its tool gateway"},
	{"never a caller", "the search service is not allowed to use its tool gateway"},
}

// WithTokenFile is the catalog with every gateway request carrying the token in the file at path,
// read again for each request because the file is renewed in place. An empty path sends none.
func (g *GatewayCatalog) WithTokenFile(path string) *GatewayCatalog {
	with := *g
	with.tokenFile = path
	return &with
}

// authorize puts the token on a gateway request. The error never holds the token or the path.
func (g *GatewayCatalog) authorize(request *http.Request) error {
	if g.tokenFile == "" {
		return nil
	}
	data, err := os.ReadFile(g.tokenFile)
	token := strings.TrimSpace(string(data))
	if err != nil || token == "" || strings.ContainsAny(token, " \t\r\n") {
		return catalogErr("the search service could not read its identity for the tool gateway%s", refusalAdvice)
	}
	request.Header.Set("Authorization", "Bearer "+token)
	return nil
}

// gatewayRefusal is the error for a 401 or 403 the gateway itself wrote, or nil for any other reply.
func gatewayRefusal(status int, body []byte) error {
	if status != http.StatusUnauthorized && status != http.StatusForbidden {
		return nil
	}
	var reply map[string]any
	if decodeJSON(body, &reply) != nil {
		return nil
	}
	said, isText := reply["error"].(string)
	if !isText || !strings.HasPrefix(said, refusalPrefix) {
		return nil
	}
	return catalogErr("%s%s", refusalReason(status, said), refusalAdvice)
}

func refusalReason(status int, said string) string {
	if status == http.StatusUnauthorized {
		return "the tool gateway did not accept the search service's identity"
	}
	for _, known := range gatewayRefusals {
		if strings.Contains(said, known.marker) {
			return known.reason
		}
	}
	return "the tool gateway refused the search service's request"
}
