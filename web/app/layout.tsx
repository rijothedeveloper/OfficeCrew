import type { Metadata } from "next";

export const metadata: Metadata = {
  title: "OfficeCrew",
  description: "Staff app, customer portal and quote pages for OfficeCrew.",
};

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
