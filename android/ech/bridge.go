//go:build android

package main

/*
#include <stdlib.h>
*/
import "C"
import "encoding/json"

//export PerformRequest
func PerformRequest(input *C.char) *C.char {
	var in request
	if input == nil || json.Unmarshal([]byte(C.GoString(input)), &in) != nil {
		return C.CString(`{"error":"无效请求"}`)
	}
	out := perform(in)
	data, err := json.Marshal(out)
	if err != nil {
		return C.CString(`{"error":"无法处理响应"}`)
	}
	return C.CString(string(data))
}
