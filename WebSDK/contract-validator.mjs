import Ajv2020 from "ajv/dist/2020.js"
import { readFileSync } from "node:fs"

export const validator = new Ajv2020({ strictRequired: false, allowUnionTypes: true })
validator.addKeyword({
  keyword: "maxUtf8Bytes", type: "string", schemaType: "number",
  validate: (limit, value) => Buffer.byteLength(value, "utf8") <= limit
})
const schema = new URL("../Contracts/v1/envelope.schema.json", import.meta.url)
export const validateEnvelope = validator.compile(JSON.parse(readFileSync(schema, "utf8")))
