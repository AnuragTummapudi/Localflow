import React from "react";

interface BrandMarkIconProps {
  size?: number;
  className?: string;
}

/**
 * LocalFlow's wave mark, the line from the app icon. Draws in `currentColor` so it follows the
 * neutral foreground treatment of the surface that contains it.
 */
export function BrandMarkIcon({ size = 24, className }: BrandMarkIconProps) {
  return (
    <svg
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      className={className}
      aria-hidden="true"
    >
      <polyline
        points="2,12.5 5,15 8.5,8 12,16 15.5,8 19,14 22,12.5"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinejoin="round"
        strokeLinecap="round"
      />
    </svg>
  );
}
