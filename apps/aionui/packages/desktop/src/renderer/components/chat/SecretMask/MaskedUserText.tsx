/** Sent user text with recognized credentials drawn masked; the string itself is never altered. */
import React, { useMemo } from 'react';
import SecretText from './SecretText';
import { sharedSecretRule, splitSecrets } from './secret-rule';

/**
 * Render `text` with each credential masked after its first characters and a per-value reveal control.
 * Display only: copy actions and the model keep reading the original `text`.
 */
const MaskedUserText: React.FC<{ text: string }> = ({ text }) => {
  const segments = useMemo(() => splitSecrets(text, sharedSecretRule()), [text]);
  if (segments.length === 0) return <>{text}</>;
  let offset = 0;
  return (
    <>
      {segments.map((segment) => {
        const key = offset;
        offset += segment.kind === 'secret' ? segment.raw.length : segment.text.length;
        return segment.kind === 'secret' ? (
          <SecretText key={key} raw={segment.raw} masked={segment.masked} />
        ) : (
          <React.Fragment key={key}>{segment.text}</React.Fragment>
        );
      })}
    </>
  );
};

export default MaskedUserText;
