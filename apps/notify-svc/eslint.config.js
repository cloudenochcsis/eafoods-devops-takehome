module.exports = [
  {
    files: ["**/*.js"],
    languageOptions: {
      sourceType: "commonjs",
      globals: { require: "readonly", module: "writable", process: "readonly", console: "readonly", fetch: "readonly" },
    },
    rules: {
      "no-undef": "error",
      "no-unused-vars": "error",
    },
  },
];
