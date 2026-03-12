import os
import yaml
from typing import Any, Dict
from pathlib import Path

def load_config(config_path: str = "config/system.yaml") -> Dict[str, Any]:
    """
    Load configuration from YAML file and substitute environment variables.
    Format: ${VAR_NAME:-default_value}
    """
    path = Path(config_path)
    if not path.exists():
        raise FileNotFoundError(f"Config file not found: {config_path}")

    with open(path, 'r') as f:
        content = f.read()
    
    # Simple environment variable substitution
    # Note: This is a basic implementation. For production, consider using libraries like 'python-dotenv' or 'pydantic-settings'
    # but since I need to keep dependencies minimal or strictly managed, I'll do a simple pass.
    
    # Alternatively, we rely on the yaml loader if we had a custom constructor, 
    # but expanding before load is safer for simple string replacements.
    import re
    
    pattern = re.compile(r'\$\{([^}^{]+)\}')
    
    def replace_env(match):
        env_var = match.group(1)
        default = None
        
        if ":-" in env_var:
            env_var, default = env_var.split(":-", 1)
            
        value = os.environ.get(env_var, default)
        
        if value is None:
            # If no default and not in env, leave it as is or raise error? 
            # For now, let's return the original string to make it obvious, or empty string.
            # Leaving it empty might break types. Let's return the placeholder or a warning.
            print(f"Warning: Environment variable {env_var} not set and no default provided.")
            return "" 
            
        return value

    # We need to be careful not to replace non-string values if they just happen to match, 
    # but YAML is text. The substitution should happen on the text content.
    expanded_content = pattern.sub(replace_env, content)
    
    try:
        config = yaml.safe_load(expanded_content)
        return config
    except yaml.YAMLError as e:
        print(f"Error parsing YAML config: {e}")
        raise

if __name__ == "__main__":
    # Test loading
    try:
        cfg = load_config()
        print("Config loaded successfully:")
        print(cfg)
    except Exception as e:
        print(f"Failed to load config: {e}")
