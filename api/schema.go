// Copyright (C) 2026 The OpenEverest Contributors
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

package pmm

import (
	_ "embed"
	"fmt"

	apiextensionsv1 "k8s.io/apiextensions-apiserver/pkg/apis/apiextensions/v1"
	"sigs.k8s.io/yaml"
)

// The schemas are generated from the types with classgen, the class
// generator of provider-sdk; make generate runs it and copies them into the
// chart, whose MonitoringClass publishes them. provider-sdk reads the two
// files by name at the module root, so keep their names and location.
//
// classgen runs as a tool of the controller's module, in the directory
// above, which requires this module through a replace: classgen writes for
// the OpenEverest core of the module it runs in, and refuses to run anywhere
// else, so the schemas and the chart's stamp come from the core the
// controller links. This module requires nothing from OpenEverest, so the
// providers that import it don't either.
//
//go:generate -command classgen go -C .. tool classgen --package github.com/openeverest/monitoring-pmm/api
//go:generate classgen --type DestinationParameters --output api/zz_generated.destination-parameters.yaml
//go:generate classgen --type InstanceParameters --output api/zz_generated.instance-parameters.yaml

//go:embed zz_generated.destination-parameters.yaml
var destinationParametersSchema []byte

//go:embed zz_generated.instance-parameters.yaml
var instanceParametersSchema []byte

// DestinationParametersSchema returns the OpenAPI v3 schema of
// DestinationParameters, the destinationParametersSchema of the pmm class.
func DestinationParametersSchema() *apiextensionsv1.JSONSchemaProps {
	return mustSchema("DestinationParameters", destinationParametersSchema)
}

// InstanceParametersSchema returns the OpenAPI v3 schema of
// InstanceParameters, the instanceParametersSchema of the pmm class.
func InstanceParametersSchema() *apiextensionsv1.JSONSchemaProps {
	return mustSchema("InstanceParameters", instanceParametersSchema)
}

func mustSchema(typeName string, data []byte) *apiextensionsv1.JSONSchemaProps {
	s := &apiextensionsv1.JSONSchemaProps{}
	if err := yaml.UnmarshalStrict(data, s); err != nil {
		panic(fmt.Sprintf("the embedded schema of %s is invalid, run go generate: %v", typeName, err))
	}
	return s
}
