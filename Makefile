.PHONY: fmt lint

fmt: ## Format Lua sources with stylua
	stylua .

lint: ## Lint Lua sources with selene
	selene .
