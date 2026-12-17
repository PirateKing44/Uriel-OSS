import classNames from 'classnames';
import React from 'react';
import css from './ShortcutsReference.module.css';

/** Keycaps for one binding. Windows-style bindings carry '+' separators between caps. */
const ShortcutKeys: React.FC<{ keys: readonly string[]; className?: string }> = ({ keys, className }) => (
  <span className={classNames(css.keys, className)} aria-hidden='true'>
    {keys.map((key, index) =>
      key === '+' ? (
        <span key={`${key}-${index}`} className={css.plus}>
          +
        </span>
      ) : (
        <kbd key={`${key}-${index}`} className={css.keycap}>
          {key}
        </kbd>
      )
    )}
  </span>
);

export default ShortcutKeys;
