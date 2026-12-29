package compare

import (
	"slices"
	"testing"
)

func TestOnlyASetTokenFileIsPassedToAServer(t *testing.T) {
	const entry = TokenFileVar + "=/t/token"
	if slices.Contains(environment(Options{Gateway: "g"}, "/bin"), entry) {
		t.Error("no token file, no variable")
	}
	if env := environment(Options{Gateway: "g", TokenFile: "/t/token"}, "/bin"); !slices.Contains(env, entry) {
		t.Errorf("the variable is missing: %v", env)
	}
}
