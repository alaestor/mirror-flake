package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"mime"
	"net/http"
	"net/http/httputil"
	"strconv"
	"strings"
)

const maxImageReplyBytes = 32 << 20

// Bind the wire representation to the endpoint. JSON is also the default
// for clients that omit Content-Type.
func validRequest(r *http.Request, edit bool) bool {
	if r.URL.RawQuery != "" || r.Header.Get("Upgrade") != "" || r.Header.Get("Content-Encoding") != "" || len(r.Header.Values("Content-Type")) > 1 {
		return false
	}
	if edit || r.Header.Get("Content-Type") == "" {
		return true
	}
	typ, params, err := mime.ParseMediaType(r.Header.Get("Content-Type"))
	return err == nil && typ == "application/json" && (params["charset"] == "" || strings.EqualFold(params["charset"], "utf-8"))
}

func setUpstream(pr *httputil.ProxyRequest, backend *Backend, body []byte, contentType string) {
	out := pr.Out
	out.URL.RawPath = ""
	out.URL.ForceQuery = false
	pr.SetURL(backend.URL)
	out.Host = backend.HostHeader
	out.Header = make(http.Header)
	out.Header.Set("Content-Type", contentType)
	if pr.In.Header.Get("Accept") == "text/event-stream" {
		out.Header.Set("Accept", "text/event-stream")
	} else {
		out.Header.Set("Accept", "application/json, text/event-stream")
	}
	out.Trailer = nil
	out.Body = io.NopCloser(bytes.NewReader(body))
	out.ContentLength = int64(len(body))
	out.TransferEncoding = nil
	out.GetBody = nil
}

// Do not let backend routing, cookies, or trailers become public API.
func filterResponse(resp *http.Response, image bool, limit int64) error {
	if resp.StatusCode < 200 || resp.StatusCode/100 == 3 || resp.Header.Get("Content-Encoding") != "" {
		return errors.New("unsupported upstream response")
	}
	typ, _, _ := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	retry := resp.Header.Get("Retry-After")
	resp.Header = make(http.Header)
	resp.Trailer = nil
	if image {
		if resp.StatusCode != http.StatusOK || typ != "application/json" {
			return errors.New("unexpected image response")
		}
		return imageReply(resp, maxImageReplyBytes)
	}
	if resp.ContentLength > limit {
		return errors.New("upstream response too large")
	}
	// Signal overflow instead of returning a clean EOF on a truncated stream.
	resp.Body = http.MaxBytesReader(nil, resp.Body, limit)
	switch typ {
	case "application/json", "text/event-stream", "text/plain":
		resp.Header.Set("Content-Type", typ)
	case "":
		if resp.ContentLength != 0 {
			return errors.New("missing upstream content type")
		}
	default:
		return errors.New("unsupported upstream content type")
	}
	if _, err := strconv.ParseUint(retry, 10, 32); err == nil {
		resp.Header.Set("Retry-After", retry)
	}
	return nil
}

func imageReply(resp *http.Response, limit int64) error {
	if resp.ContentLength > limit {
		return errors.New("image response too large")
	}
	raw, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	if err != nil {
		return err
	}
	if int64(len(raw)) > limit {
		return errors.New("image response too large")
	}
	// Rebuild the public envelope instead of passing through backend fields.
	var reply struct {
		Created int64 `json:"created,omitempty"`
		Data    []struct {
			Image string `json:"b64_json"`
		} `json:"data"`
	}
	if json.Unmarshal(raw, &reply) != nil || len(reply.Data) == 0 {
		return errors.New("invalid image response")
	}
	for _, item := range reply.Data {
		n, err := io.Copy(io.Discard, base64.NewDecoder(base64.StdEncoding.Strict(), strings.NewReader(item.Image)))
		if err != nil || n == 0 {
			return errors.New("invalid base64 image")
		}
	}
	body, err := json.Marshal(reply)
	if err != nil {
		return err
	}
	resp.Body.Close()
	resp.Body = io.NopCloser(bytes.NewReader(body))
	resp.ContentLength = int64(len(body))
	resp.Header.Set("Content-Type", "application/json")
	resp.Header.Set("Content-Length", strconv.Itoa(len(body)))
	return nil
}
