// Public connection settings only. Passwords and device tokens never belong here.
const defaultPrototypeApiUrl =
    'https://example.invalid';

const prototypeApiUrl = String.fromEnvironment(
  'RASTRO_API_URL',
  defaultValue: defaultPrototypeApiUrl,
);

const prototypeLoginEnabled = bool.fromEnvironment(
  'RASTRO_LOGIN',
  defaultValue: true,
);
