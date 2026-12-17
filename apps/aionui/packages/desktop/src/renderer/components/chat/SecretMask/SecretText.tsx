/**
 * Adapted from DeepSeek Harness (MIT, © 2026 DeepSeek), commit
 * fcc0ad462172522aaf5c93a7b2e01f6b9f0b0159:
 * packages/client/ui-secret-mask/src/client/SecretText.tsx
 * Changes: Arco Button and icon-park eye icons replace the raw button and SVG;
 * react-i18next replaces the slot locale seat.
 */

/** Masked credential presentation with a per-value reveal control. */
import { Button } from '@arco-design/web-react';
import { PreviewCloseOne, PreviewOpen } from '@icon-park/react';
import React, { useState } from 'react';
import { useTranslation } from 'react-i18next';
import { MASK } from './credential-masks';
import css from './SecretText.module.css';

const MASK_RUNS = new RegExp(`(\\${MASK}+)`, 'u');

/**
 * Split the masked form into kept text and mask runs. Mask runs keep their
 * characters for copying and assistive technology but draw centered marks,
 * because a font's own asterisk sits near the cap height.
 */
const MaskedText: React.FC<{ masked: string }> = ({ masked }) => {
  let offset = 0;
  return (
    <>
      {masked.split(MASK_RUNS).map((part) => {
        const key = offset;
        offset += part.length;
        if (part === '') return null;
        return part.startsWith(MASK) ? (
          <span key={key} className={css.mask}>
            {part}
          </span>
        ) : (
          <span key={key}>{part}</span>
        );
      })}
    </>
  );
};

type SecretTextProps = {
  /** Display form of the credential. */
  masked: string;
  /** Original spelling of the credential. */
  raw: string;
  /** Whether to show the reveal control (false draws the masked form only). */
  interactive?: boolean;
};

/**
 * Draw one credential masked; interactive text adds a control that reveals or hides this value.
 * Every mount, and every different original value at the same position, starts masked.
 */
const SecretText: React.FC<SecretTextProps> = ({ masked, raw, interactive = true }) => {
  const { t } = useTranslation();
  // Holding the revealed value instead of a flag re-masks a different credential that reuses this element.
  const [revealedRaw, setRevealedRaw] = useState<string | undefined>();
  const revealed = interactive && revealedRaw === raw;
  const label = t(revealed ? 'messages.secret.hide' : 'messages.secret.reveal');
  return (
    <span className={css.secret} data-secret=''>
      <span className={css.value}>{revealed ? raw : <MaskedText masked={masked} />}</span>
      {interactive && (
        <Button
          type='text'
          size='mini'
          className={css.toggle}
          aria-pressed={revealed}
          aria-label={label}
          title={label}
          icon={revealed ? <PreviewCloseOne theme='outline' size='14' /> : <PreviewOpen theme='outline' size='14' />}
          onClick={() => {
            setRevealedRaw(revealed ? undefined : raw);
          }}
        />
      )}
    </span>
  );
};

export default SecretText;
