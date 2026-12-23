package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"net/url"
	"strconv"
	"strings"
)

// The typed decoder has already checked the schema. Walk the original
// documents too, because decoding a duplicate or null can erase policy.
func checkConfigFields(data []byte) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	var check func() error
	check = func() error {
		token, err := dec.Token()
		if err != nil {
			return err
		}
		switch token {
		case nil:
			return errors.New("omit optional fields instead of setting null")
		case json.Delim('{'), json.Delim('['):
			var names []string
			for dec.More() {
				if token == json.Delim('{') {
					key, err := dec.Token()
					if err != nil {
						return err
					}
					name, ok := key.(string)
					if !ok {
						return errors.New("invalid configuration field")
					}
					for _, prev := range names {
						if strings.EqualFold(prev, name) {
							return errors.New("duplicate configuration field")
						}
					}
					names = append(names, name)
				}
				if err := check(); err != nil {
					return err
				}
			}
			_, err = dec.Token()
			return err
		}
		return nil
	}
	return check()
}

func validAuthority(host string) bool {
	u, err := url.Parse("http://" + host)
	if err != nil || u.Hostname() == "" || u.Host != host || strings.HasSuffix(host, ":") {
		return false
	}
	if u.Port() != "" {
		n, err := strconv.ParseUint(u.Port(), 10, 16)
		return err == nil && n != 0
	}
	return true
}
