package discovery

import (
	"testing"
)

func TestObservedProductTracksCardReplacementAndRemoval(t *testing.T) {
	const productKey = "discovery.opiproject.org/product-name"
	a := &Annotator{}
	have := map[string]string{"example.test/keep": "yes"}
	for _, model := range []string{"BlueField-3", "BlueField-2"} {
		device := StaticDevice(NVIDIAVendorID, "MTEXAMPLE0002", "0000:03:00.0", model)
		got, err := a.desiredAnnotations(have, Assignment{Bound: true, Device: device})
		if err != nil {
			t.Fatal(err)
		}
		if got[productKey] != model {
			t.Fatalf("observed product = %q, want current card %q", got[productKey], model)
		}
		have = got
	}
	got, err := a.desiredAnnotations(have, Assignment{Clear: true})
	if err != nil {
		t.Fatal(err)
	}
	if _, exists := got[productKey]; exists {
		t.Fatal("removed card retained its product identity")
	}
	if got["example.test/keep"] != "yes" {
		t.Fatal("inventory cleanup removed unrelated annotations")
	}
}

func TestRemovedProductOnlyIdentityIsCleared(t *testing.T) {
	assignments := AssignDevices([]DPUView{{
		Name: "gone", Annotations: map[string]string{"discovery.opiproject.org/product-name": "BlueField-3"},
	}}, nil)
	if !assignments["gone"].Clear {
		t.Fatal("a stale product stamp must be cleared even without serial/PCI")
	}
}
