const { execSync, spawnSync } = require('child_process');
const fs = require('fs');
const path = require('path');

/**
 * Signing identity for the macOS app (a SHA-1 hash or certificate name).
 * The public build script sets it to a Developer ID Application identity. `-` requests an
 * explicit ad-hoc developer build. A release build without an explicit identity fails before
 * packaging, so a local certificate can never sign a public artifact by accident.
 */
const SIGN_IDENTITY_ENV = 'URIELOSS_MAC_SIGN_IDENTITY';
const ADHOC_IDENTITY = '-';

/** @returns {'none' | 'adhoc' | 'certificate'} */
function describeSignature(appPath) {
  const result = spawnSync('codesign', ['-dvv', appPath], { encoding: 'utf8' });
  const output = `${result.stdout || ''}${result.stderr || ''}`;
  if (result.status !== 0) return 'none';
  if (/^Signature=adhoc$/m.test(output)) return 'adhoc';
  return /^Authority=/m.test(output) ? 'certificate' : 'adhoc';
}

function loadOsxSign() {
  // The same @electron/osx-sign electron-builder signs with; not a direct dependency.
  const builderDir = path.dirname(require.resolve('electron-builder/package.json'));
  const appBuilderDir = path.dirname(require.resolve('app-builder-lib/package.json', { paths: [builderDir] }));
  return require(require.resolve('@electron/osx-sign', { paths: [appBuilderDir] }));
}

async function signWithIdentity(context, appPath, identity) {
  const config = context.packager.platformSpecificBuildOptions || {};
  const projectDir = context.packager.info.projectDir;
  const hardenedRuntime = config.hardenedRuntime !== false;
  const entitlements = config.entitlements ? path.resolve(projectDir, config.entitlements) : undefined;
  const entitlementsInherit = config.entitlementsInherit
    ? path.resolve(projectDir, config.entitlementsInherit)
    : entitlements;
  for (const file of [entitlements, entitlementsInherit]) {
    if (hardenedRuntime && (!file || !fs.existsSync(file))) {
      throw new Error(`Hardened runtime needs the Electron entitlements file; not found: ${file}`);
    }
  }

  const { signAsync } = loadOsxSign();
  await signAsync({
    app: appPath,
    identity,
    // The identity was checked by build-macos-public.sh; osx-sign's own lookup only knows the
    // Developer ID and Mac Developer prefixes.
    identityValidation: false,
    platform: 'darwin',
    type: 'distribution',
    version: context.packager.config.electronVersion || undefined,
    preAutoEntitlements: false,
    optionsForFile: (filePath) => ({
      hardenedRuntime,
      entitlements: filePath === appPath ? entitlements : entitlementsInherit,
    }),
  });

  execSync(`codesign --verify --deep --strict "${appPath}"`, { stdio: 'inherit' });
  if (describeSignature(appPath) !== 'certificate') {
    throw new Error(`${appPath} is not certificate-signed after signing with ${identity}`);
  }
  const requirement = spawnSync('codesign', ['-d', '-r', '-', appPath], { encoding: 'utf8' });
  console.log(`${`${requirement.stdout || ''}${requirement.stderr || ''}`.trim()}`);
}

exports.default = async function afterSign(context) {
  const { electronPlatformName, appOutDir } = context;

  if (electronPlatformName !== 'darwin') {
    return;
  }

  const appName = context.packager.appInfo.productFilename;
  const appPath = `${appOutDir}/${appName}.app`;
  const requestedIdentity = (process.env[SIGN_IDENTITY_ENV] || '').trim();

  if (!requestedIdentity) {
    throw new Error(
      `${SIGN_IDENTITY_ENV} must be set to "-" for an ad-hoc developer build or a Developer ID Application identity`
    );
  }

  if (requestedIdentity !== ADHOC_IDENTITY) {
    if (!requestedIdentity.startsWith('Developer ID Application:')) {
      throw new Error(`${SIGN_IDENTITY_ENV} must name a Developer ID Application certificate`);
    }
    console.log(`Signing ${appName} with certificate identity ${requestedIdentity}...`);
    await signWithIdentity(context, appPath, requestedIdentity);
  } else {
    console.warn(
      `WARNING: ${SIGN_IDENTITY_ENV}=- applies an ad-hoc signature. This build cannot auto-update, ` +
        'and installing it resets Keychain grants (users are signed out).'
    );
    execSync(`codesign --force --deep --sign - "${appPath}"`, { stdio: 'inherit' });
    return;
  }
};

exports.describeSignature = describeSignature;
