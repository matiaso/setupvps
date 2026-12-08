// Node-RED settings written by setupvps on first install; later re-runs keep your changes.
// Full reference: https://nodered.org/docs/user-guide/runtime/settings-file
module.exports = {
  flowFile: "flows.json",
  flowFilePretty: true,
  credentialSecret: process.env.NODE_RED_CREDENTIAL_SECRET,   // encrypts saved credentials
  uiPort: process.env.PORT || 1880,
  // The editor and its API need a login. The password is the one shown at the end of setup.
  adminAuth: {
    type: "credentials",
    users: [{ username: "admin", password: process.env.NODE_RED_ADMIN_HASH, permissions: "*" }]
  },
  // Flows' own HTTP endpoints (http in nodes) are public at https://nodered.<domain>/<path>.
  httpNodeRoot: "/",
  diagnostics: { enabled: false },
  logging: { console: { level: "info", metrics: false, audit: false } },
  editorTheme: { projects: { enabled: false }, tours: false },
  functionExternalModules: true,
  exportGlobalContextKeys: false
};
