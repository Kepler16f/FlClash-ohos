//go:build openharmony && cgo

package main

//#include <stdlib.h>
import "C"
import (
	"core"
	"sync"
	"unsafe"
)

type tunCallbacks struct {
	callback unsafe.Pointer
}

func (c tunCallbacks) Protect(fd int) bool {
	return protect(c.callback, fd)
}

func (c tunCallbacks) ResolveUid(protocol int, source, target string) int {
	return resolveUid(c.callback, protocol, source, target)
}

func (c tunCallbacks) ResolvePackage(uid int) string {
	return ""
}

var (
	tunCallbackMu sync.Mutex
	tunCallback   unsafe.Pointer

	eventCallbackMu sync.Mutex
	eventCallback   unsafe.Pointer
)

func replaceTunCallback(next unsafe.Pointer) {
	tunCallbackMu.Lock()
	prev := tunCallback
	tunCallback = next
	tunCallbackMu.Unlock()
	if prev != nil {
		releaseObject(prev)
	}
}

//export invokeMethod
func invokeMethod(callback unsafe.Pointer, paramsChar *C.char) {
	params := takeCString(paramsChar)
	core.InvokeMethod(params, func(result []byte) {
		invokeResult(callback, string(result))
		releaseObject(callback)
	})
}

//export startTUN
func startTUN(callback unsafe.Pointer, fd C.int, stackChar, addressChar, dnsChar, optionsChar *C.char) bool {
	stack := takeCString(stackChar)
	address := takeCString(addressChar)
	dns := takeCString(dnsChar)
	options := takeCString(optionsChar)
	if options == "" {
		options = "{}"
	}
	started := core.StartTun(tunCallbacks{callback: callback}, int(fd), stack, address, dns, options)
	if !started {
		releaseObject(callback)
		return false
	}
	replaceTunCallback(callback)
	return true
}

//export quickSetup
func quickSetup(callback unsafe.Pointer, initParamsChar, setupParamsChar *C.char) {
	initParams := takeCString(initParamsChar)
	setupParams := takeCString(setupParamsChar)
	core.QuickSetup(initParams, setupParams, func(message string) {
		invokeResult(callback, message)
		releaseObject(callback)
	})
}

//export setEventListener
func setEventListener(listener unsafe.Pointer) {
	eventCallbackMu.Lock()
	prev := eventCallback
	eventCallback = listener
	eventCallbackMu.Unlock()

	if listener == nil {
		core.SetEventListener(nil)
	} else {
		core.SetEventListener(func(data []byte) {
			invokeResult(listener, string(data))
		})
	}
	if prev != nil {
		releaseObject(prev)
	}
}

//export getTotalTraffic
func getTotalTraffic(onlyStatisticsProxy bool) *C.char {
	return C.CString(core.GetTotalTraffic(onlyStatisticsProxy))
}

//export getTraffic
func getTraffic(onlyStatisticsProxy bool) *C.char {
	return C.CString(core.GetTraffic(onlyStatisticsProxy))
}

//export stopTun
func stopTun() {
	core.StopTun()
	replaceTunCallback(nil)
}

//export startListener
func startListener() {
	core.StartListener()
}

//export stopListener
func stopListener() {
	core.StopListener()
}

//export forceGC
func forceGC() {
	core.ForceGC()
}

//export updateDns
func updateDns(s *C.char) {
	core.UpdateDns(takeCString(s))
}

//export resetNetwork
func resetNetwork() {
	core.ResetNetwork()
}

func main() {}
