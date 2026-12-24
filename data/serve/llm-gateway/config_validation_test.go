package main

import (
	"strings"
	"testing"
)

func TestConfigurationBoundaries(t *testing.T) {
	const backend = `"backends":[{"name":"b","url":"http://backend.test:8080"}]`
	for _, field := range []string{
		`"listen":"0.0.0.0:8088"`, `"listen":"[::]:8088"`,
		`"maxInferenceDuration":"0s"`, `"maxResponseBytes":0`,
		`"maxRequestBytes":33554433`, `"pollInterval":"5ms"`, `"probeTimeout":"2h"`,
		`"upstreamTimeout":null`, `"pollInterval":"5s","PollInterval":"6s"`,
	} {
		if _, err := ParseConfig([]byte("{" + field + "," + backend + "}")); err == nil {
			t.Errorf("accepted %s", field)
		}
	}
	for _, addr := range []string{
		"http://backend.test/./prefix", "http://backend.test/prefix/..",
		"http://user@backend.test", "http://backend.test:70000", "http://backend.test?query", "http://:8080",
	} {
		if _, err := ParseConfig([]byte(`{"backends":[{"name":"b","url":"` + addr + `"}]}`)); err == nil || strings.Contains(err.Error(), addr) {
			t.Errorf("expected sanitized URL error, got %v", err)
		}
	}
	for _, field := range []string{`"backends":null`, `"rpm":60001`, `"models":["m"]`, `"maxConcurrent":null`} {
		if _, err := ParseKeys([]byte(`{"keys":[{"name":"test","models":["*"],"token":"` + fixtureToken + `",` + field + `}]}`)); err == nil {
			t.Errorf("accepted %s", field)
		}
	}
}
