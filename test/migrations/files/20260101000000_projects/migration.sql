CREATE TABLE `project` (
	`id` integer PRIMARY KEY,
	`name` text NOT NULL
) STRICT;
--> statement-breakpoint
CREATE UNIQUE INDEX `project_name_unique` ON `project` (`name`);
